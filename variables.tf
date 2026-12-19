variable "app_dependency_ids" {
  description = "Ids of resources every Logic App in this call waits for before it is created or changed, used only for ordering. Pass the storage private endpoint ids (and the private DNS zone link ids) of private_storage apps here, and the Key Vault private endpoint's when the vault holding the storage connection string is private, so the app's first start can reach its storage and resolve its Key Vault references. Feed it from resources outside this module, such as the private-endpoint module's ids output: a value that depends on this module's own logic app outputs would be a cycle."
  type        = list(string)
  default     = []
}

variable "key_vault_api_version" {
  description = "API version for the Microsoft.KeyVault/vaults/secrets PUT (an Azure Resource Manager call through azapi_resource_action) that writes each created storage account's connection string to Key Vault."
  type        = string
  default     = "2024-11-01"

  validation {
    condition     = can(regex("^\\d{4}-\\d{2}-\\d{2}(-preview)?$", var.key_vault_api_version))
    error_message = "key_vault_api_version must look like 2024-11-01."
  }
}

variable "location" {
  description = "Azure region for all resources in this module."
  type        = string
}

variable "logic_apps" {
  description = <<-DESC
    Logic App Standard apps keyed by name. A Logic App Standard is a Functions-host app under the
    hood, so this module mirrors the function app modules: fast to get going (an entry with just a
    name gets a dedicated plan and a storage account), flexible when it matters (the full
    site_config, connection strings, identity, and VNet surface).

    PLAN: exactly one of service_plan_key (a plan from service_plans), service_plan_id (bring your
    own), or neither (a dedicated WS1 workflow-standard plan is created).

    STORAGE: azurerm_logic_app_standard only takes a storage account name and ACCESS KEY, or a Key
    Vault secret holding the connection string, so storage is keys-on (see the README for why the
    identity-based storage Learn allows on an App Service Environment v3 is out of reach here).
    create_storage_account (default) builds one with secure defaults; or bring your own with
    storage_account_name + storage_account_access_key, or with storage_key_vault_secret_id (a Key
    Vault secret holding the whole connection string; needs key_vault_reference_identity_id and
    storage_account_share_name, see the README). storage_account_share_name sets the content share
    (WEBSITE_CONTENTSHARE); unset, the provider uses <app name>-content.

    STORAGE CONNECTION STRING IN KEY VAULT (created storage, the default): the module writes the
    created account's connection string to storage_key_vault_id (an RBAC vault, through Azure
    Resource Manager, so the vault can be private and the runner needs no data role or network
    path), creates a user-assigned identity per app, grants it Key Vault Secrets User on that one
    secret, waits for the role, and gives the app the secret as storage_key_vault_secret_id, so
    AzureWebJobsStorage and WEBSITE_CONTENTAZUREFILECONNECTIONSTRING are Key Vault references,
    not keys. It also creates the content share and sets WEBSITE_SKIP_CONTENTSHARE_VALIDATION = 1,
    as Learn asks for a Key Vault content connection string. The app must reach the vault: an app
    on an App Service Environment v3 or with VNet integration through a private endpoint (pass its
    id in app_dependency_ids), an app without either only through the vault's public endpoint.
    Bring key_vault_reference_identity_id to use your own identity instead (listed in identity and
    granted Key Vault Secrets User before the app is created). storage_connection_string_in_key_vault
    = false puts the connection string in app settings instead, as 5.1.x did.

    STORAGE HARDENING (created storage): TLS 1.2, HTTPS only, no anonymous access, infrastructure
    encryption, Microsoft Entra ID as the portal's default, no local users, copies only within the
    tenant, and no cross-tenant replication. Shared keys stay on, as the provider gives the app no
    other way to its storage.

    STORAGE IDENTITY: the created account gets an identity of its own, separate from the app's,
    which a network security perimeter needs for traffic between the resources in it. Same
    convention as identity: unset means SystemAssigned, storage_account_identity = { type = "None" }
    means none, and UserAssigned types take identity_ids. Created storage only.

    PRIVATE STORAGE: private_storage = true (created storage only) turns public network access off
    on the account, denies by default with the AzureServices bypass, and creates the content share
    (the platform cannot create it on an account it cannot reach). The app needs
    virtual_network_subnet_id (or a plan on an App Service Environment v3), and you create the
    blob, queue, table and file private endpoints from the storage_private_endpoint_connections
    output. With virtual_network_subnet_id (regional VNet integration), vnet_content_share_enabled
    and site_config.vnet_route_all_enabled default to true. Keys stay on: Microsoft does not support
    disabling them on Workflow Standard plans.

    APP SERVICE ENVIRONMENT v3: an app on an Isolated v2 plan from service_plans gets
    vnet_content_share_enabled = true and the app setting WEBSITE_VNET_ROUTE_ALL = 1, with or
    without private storage, because Azure reports both for an app on an ASE and a plan without
    them shows an in-place update every time. The module cannot tell whether a plan brought by
    service_plan_id is on an ASE, so set the two yourself there; your own values always win.

    ALWAYS ON: site_config.always_on defaults to true for an app on an Isolated v2 plan from
    service_plans (an App Service Environment v3). That is a dedicated plan, where the Functions
    host goes idle after a few minutes without HTTP traffic, so Recurrence and other non-HTTP
    triggers would stop firing. Set it yourself for an ASE plan brought by service_plan_id.

    IDENTITY: system-assigned by default, which is what managed API connections with
    ManagedServiceIdentity auth and Entra ID ingestion use. An app whose storage secret the module
    writes also gets the module's user-assigned Key Vault reference identity. Set identity to add
    user-assigned identities, or identity = { type = "None" } for none (which needs
    storage_connection_string_in_key_vault = false, or storage you bring).

    APP INSIGHTS: app_insights_connection_string becomes the APPLICATIONINSIGHTS_CONNECTION_STRING
    app setting. For Entra ID ingestion set grant_app_insights_metrics_publisher = true with
    app_insights_id: the module grants Monitoring Metrics Publisher to the system identity and sets
    APPLICATIONINSIGHTS_AUTHENTICATION_STRING = Authorization=AAD. If that role is granted outside
    the module, set app_insights_metrics_publisher_granted = true instead. Without either, the auth
    string is not set, because ingestion without the role is refused with 403.

    CLIENT CERTIFICATES: client_certificate_mode defaults to Optional. azurerm's default is
    Required, and the provider turns client certificates on whenever a mode is set, so under
    Required every call to the app's public hostname without a certificate gets 403: HTTP Request
    triggers, callback URLs and run output links. Set Required on an app that should demand one.

    APP SETTINGS: a setting of your own replaces the module's of the same name in any case.
    set_functions_worker_runtime (default true) writes FUNCTIONS_WORKER_RUNTIME = dotnet, which
    Learn lists as required for every Standard app and the provider never sets; without it an app
    on an App Service Environment v3 never starts. Set it false to leave the setting out.

    SECURE DEFAULTS overriding the provider's: https_only true, ftp_publish_basic_authentication_enabled
    and scm_publish_basic_authentication_enabled false. version defaults to ~4 (the Functions
    runtime) and the WS1 plan is workflow-standard.

    PUBLIC ACCESS: public_network_access ("Enabled" or "Disabled") replaces the 4.x
    site_config.public_network_access_enabled, which azurerm 5 removed. Unset means "Enabled",
    azurerm's default.
  DESC
  type = map(object({
    service_plan_key = optional(string)
    service_plan_id  = optional(string)

    # Storage (keys-on; created by default).
    create_storage_account                    = optional(bool, true)
    storage_account_name                      = optional(string)
    storage_account_access_key                = optional(string)
    storage_key_vault_secret_id               = optional(string)
    storage_connection_string_in_key_vault    = optional(bool, true)
    storage_key_vault_id                      = optional(string)
    storage_account_share_name                = optional(string)
    storage_account_replication_type          = optional(string, "LRS")
    storage_infrastructure_encryption_enabled = optional(bool, true)
    private_storage                           = optional(bool, false)
    storage_share_quota_gb                    = optional(number, 100)

    # The created storage account's own identity. Unset means SystemAssigned; type "None" means no
    # identity.
    storage_account_identity = optional(object({
      type         = string
      identity_ids = optional(list(string))
    }))

    # Runtime.
    version              = optional(string, "~4")
    use_extension_bundle = optional(bool)
    bundle_version       = optional(string)

    # Identity. Unset means SystemAssigned; type "None" means no identity.
    identity = optional(object({
      type         = string
      identity_ids = optional(list(string))
    }))
    key_vault_reference_identity_id = optional(string)

    # Observability. The grant flag exists because the App Insights id is usually a same-plan
    # module output (unknown until apply), and for_each keys must stay plan-known.
    app_insights_connection_string         = optional(string)
    app_insights_id                        = optional(string)
    grant_app_insights_metrics_publisher   = optional(bool, false)
    app_insights_metrics_publisher_granted = optional(bool, false)

    # Security and networking.
    https_only                               = optional(bool, true)
    client_certificate_mode                  = optional(string, "Optional")
    public_network_access                    = optional(string)
    ftp_publish_basic_authentication_enabled = optional(bool, false)
    scm_publish_basic_authentication_enabled = optional(bool, false)
    virtual_network_subnet_id                = optional(string)
    vnet_content_share_enabled               = optional(bool)
    enabled                                  = optional(bool, true)

    # Settings.
    app_settings                 = optional(map(string), {})
    set_functions_worker_runtime = optional(bool, true)
    connection_strings = optional(list(object({
      name  = string
      type  = string
      value = string
    })), [])

    site_config = optional(object({
      always_on                         = optional(bool)
      app_scale_limit                   = optional(number)
      dotnet_framework_version          = optional(string)
      elastic_instance_minimum          = optional(number)
      ftps_state                        = optional(string)
      health_check_path                 = optional(string)
      http2_enabled                     = optional(bool)
      ip_restriction_default_action     = optional(string)
      linux_fx_version                  = optional(string)
      min_tls_version                   = optional(string)
      pre_warmed_instance_count         = optional(number)
      runtime_scale_monitoring_enabled  = optional(bool)
      scm_ip_restriction_default_action = optional(string)
      scm_min_tls_version               = optional(string)
      scm_type                          = optional(string)
      scm_use_main_ip_restriction       = optional(bool)
      use_32_bit_worker_process         = optional(bool)
      vnet_route_all_enabled            = optional(bool)
      websockets_enabled                = optional(bool)

      # Removed in 5.0.0 with azurerm 5, in favour of the app's public_network_access. Kept only so
      # that a 4.x value fails loudly: Terraform drops undeclared keys without a word, which would
      # quietly plan the app with public access enabled.
      public_network_access_enabled = optional(bool)

      cors = optional(object({
        allowed_origins     = optional(list(string))
        support_credentials = optional(bool)
      }))

      ip_restrictions = optional(list(object({
        action                    = optional(string)
        description               = optional(string)
        ip_address                = optional(string)
        name                      = optional(string)
        priority                  = optional(number)
        service_tag               = optional(string)
        virtual_network_subnet_id = optional(string)
        headers = optional(list(object({
          x_azure_fdid      = optional(list(string))
          x_fd_health_probe = optional(list(string))
          x_forwarded_for   = optional(list(string))
          x_forwarded_host  = optional(list(string))
        })))
      })), [])

      scm_ip_restrictions = optional(list(object({
        action                    = optional(string)
        description               = optional(string)
        ip_address                = optional(string)
        name                      = optional(string)
        priority                  = optional(number)
        service_tag               = optional(string)
        virtual_network_subnet_id = optional(string)
        headers = optional(list(object({
          x_azure_fdid      = optional(list(string))
          x_fd_health_probe = optional(list(string))
          x_forwarded_for   = optional(list(string))
          x_forwarded_host  = optional(list(string))
        })))
      })), [])
    }), {})

    tags = optional(map(string))
  }))
  default = {}

  validation {
    condition = alltrue([
      for a in values(var.logic_apps) :
      length([for v in [a.service_plan_key, a.service_plan_id] : v if v != null]) <= 1
    ])
    error_message = "Set at most one of service_plan_key or service_plan_id per app (neither creates a dedicated WS1 plan)."
  }

  validation {
    condition = alltrue([
      for a in values(var.logic_apps) :
      a.create_storage_account || a.storage_key_vault_secret_id != null || (a.storage_account_name != null && a.storage_account_access_key != null)
    ])
    error_message = "When create_storage_account = false, provide both storage_account_name and storage_account_access_key, or storage_key_vault_secret_id (Logic App Standard needs the key or a connection string)."
  }

  validation {
    condition = alltrue([
      for a in values(var.logic_apps) :
      a.storage_key_vault_secret_id == null || (!a.create_storage_account && a.storage_account_name == null && a.storage_account_access_key == null)
    ])
    error_message = "storage_key_vault_secret_id carries the whole connection string: set create_storage_account = false and leave storage_account_name and storage_account_access_key unset."
  }

  validation {
    condition = alltrue([
      for a in values(var.logic_apps) :
      a.storage_key_vault_secret_id == null || can(regex("^https://[^/]+/secrets/[^/]+(/[^/]*)?$", a.storage_key_vault_secret_id))
    ])
    error_message = "storage_key_vault_secret_id must be a Key Vault secret URI, https://<vault>.vault.azure.net/secrets/<name>, optionally with a version."
  }

  # The default for created storage: the connection string goes to Key Vault, never into app
  # settings, so the module needs to know which vault.
  validation {
    condition = alltrue([
      for a in values(var.logic_apps) :
      !(a.create_storage_account && a.storage_connection_string_in_key_vault) || a.storage_key_vault_id != null
    ])
    error_message = "The module writes the created storage account's connection string to Key Vault, so the app reads it by reference and no key sits in its app settings: set storage_key_vault_id to an RBAC-enabled vault the app can reach, or storage_connection_string_in_key_vault = false to put the connection string in app settings as 5.1.x did."
  }

  validation {
    condition = alltrue([
      for a in values(var.logic_apps) :
      a.storage_key_vault_id == null || can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft\\.KeyVault/vaults/[^/]+$", a.storage_key_vault_id))
    ])
    error_message = "storage_key_vault_id must be a Key Vault resource id, /subscriptions/<id>/resourceGroups/<name>/providers/Microsoft.KeyVault/vaults/<name> (the keyvault module's ids output)."
  }

  validation {
    condition = alltrue([
      for a in values(var.logic_apps) :
      a.storage_key_vault_id == null || (a.create_storage_account && a.storage_connection_string_in_key_vault)
    ])
    error_message = "storage_key_vault_id is where the module writes the connection string of the storage account it creates: it needs create_storage_account = true and storage_connection_string_in_key_vault = true. For storage you bring, write your own secret and pass storage_key_vault_secret_id."
  }

  # The app reads its storage secret with a managed identity, so it needs one.
  validation {
    condition = alltrue([
      for a in values(var.logic_apps) :
      !(a.create_storage_account && a.storage_connection_string_in_key_vault) || try(a.identity.type, "") != "None"
    ])
    error_message = "storage_connection_string_in_key_vault (the default for created storage) has the app read its storage secret with a managed identity, which identity = { type = \"None\" } rules out. Leave identity unset (or give it a type), or set storage_connection_string_in_key_vault = false."
  }

  # The platform cannot resolve a Key Vault reference while it validates the content share, so the
  # module skips that validation and the share has to exist already; and the app needs the secret
  # the moment it is created, before a system-assigned identity exists to be granted access.
  validation {
    condition = alltrue([
      for a in values(var.logic_apps) :
      a.storage_key_vault_secret_id == null || (a.key_vault_reference_identity_id != null && a.storage_account_share_name != null)
    ])
    error_message = "storage_key_vault_secret_id needs key_vault_reference_identity_id (a user-assigned identity granted Key Vault Secrets User before the app is created, also listed in identity) and storage_account_share_name (a content share you created in advance)."
  }

  validation {
    condition = alltrue([
      for k, a in var.logic_apps : (a.storage_account_share_name == null && !a.private_storage && !(a.create_storage_account && a.storage_connection_string_in_key_vault)) || (
        can(regex("^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$", coalesce(a.storage_account_share_name, "${lower(k)}-content"))) &&
        !strcontains(coalesce(a.storage_account_share_name, "${lower(k)}-content"), "--")
      )
    ])
    error_message = "The content share name (storage_account_share_name, or <app name>-content for a share the module creates) must be 3 to 63 lowercase letters, digits and single hyphens, starting and ending with a letter or digit: set storage_account_share_name for an app whose name is too long."
  }

  validation {
    condition     = alltrue([for a in values(var.logic_apps) : !a.private_storage || a.create_storage_account])
    error_message = "private_storage locks down the module-created storage account: it needs create_storage_account = true. For storage you bring, set storage_account_share_name to the share you created and see the README's private networking recipe."
  }

  # Only with regional VNet integration: an app on an ASE v3 reaches its content share through the
  # ASE's own place in the VNet, and the setting does not apply there.
  validation {
    condition     = alltrue([for a in values(var.logic_apps) : !a.private_storage || a.virtual_network_subnet_id == null || a.vnet_content_share_enabled != false])
    error_message = "private_storage with virtual_network_subnet_id needs vnet_content_share_enabled: without it the app reaches its content share over the public endpoint, which private storage turns off."
  }

  # A private-storage app needs a network path to its storage: regional VNet integration, or a plan
  # on an App Service Environment v3, which is already in the network. A brought service_plan_id
  # cannot be inspected here, so that case is a check (checks.tf) rather than an error.
  validation {
    condition = alltrue([
      for a in values(var.logic_apps) :
      !a.private_storage || a.virtual_network_subnet_id != null || a.service_plan_id != null ||
      (a.service_plan_key != null && try(var.service_plans[a.service_plan_key].app_service_environment_id, null) != null)
    ])
    error_message = "private_storage needs virtual_network_subnet_id (an integration subnet delegated to Microsoft.Web/serverFarms with a path to the storage private endpoints), unless the app's plan is on an App Service Environment v3."
  }

  validation {
    condition = alltrue([
      for a in values(var.logic_apps) : a.storage_share_quota_gb >= 1 && a.storage_share_quota_gb <= 5120
    ])
    error_message = "storage_share_quota_gb must be between 1 and 5120 GiB."
  }

  validation {
    condition = alltrue([
      for a in values(var.logic_apps) :
      a.identity == null || contains(["None", "SystemAssigned", "UserAssigned", "SystemAssigned, UserAssigned"], try(a.identity.type, ""))
    ])
    error_message = "identity.type must be None, SystemAssigned, UserAssigned or \"SystemAssigned, UserAssigned\" (leave identity unset for SystemAssigned)."
  }

  validation {
    condition = alltrue([
      for a in values(var.logic_apps) : a.identity == null ? true : (
        strcontains(try(a.identity.type, ""), "UserAssigned") ? length(coalesce(try(a.identity.identity_ids, null), [])) > 0 : length(coalesce(try(a.identity.identity_ids, null), [])) == 0
      )
    ])
    error_message = "identity_ids is required for a UserAssigned identity type and not allowed for None or SystemAssigned."
  }

  validation {
    condition = alltrue([
      for a in values(var.logic_apps) :
      a.storage_account_identity == null || contains(["None", "SystemAssigned", "UserAssigned", "SystemAssigned, UserAssigned"], try(a.storage_account_identity.type, ""))
    ])
    error_message = "storage_account_identity.type must be None, SystemAssigned, UserAssigned or \"SystemAssigned, UserAssigned\" (leave storage_account_identity unset for SystemAssigned)."
  }

  validation {
    condition = alltrue([
      for a in values(var.logic_apps) : a.storage_account_identity == null ? true : (
        strcontains(try(a.storage_account_identity.type, ""), "UserAssigned") ? length(coalesce(try(a.storage_account_identity.identity_ids, null), [])) > 0 : length(coalesce(try(a.storage_account_identity.identity_ids, null), [])) == 0
      )
    ])
    error_message = "storage_account_identity.identity_ids is required for a UserAssigned identity type and not allowed for None or SystemAssigned."
  }

  # Only the module-created account takes an identity from here: storage you bring keeps whatever
  # identity you gave it, so a setting for it would otherwise do nothing without a word.
  validation {
    condition     = alltrue([for a in values(var.logic_apps) : a.storage_account_identity == null || a.create_storage_account])
    error_message = "storage_account_identity sets the identity of the module-created storage account: it needs create_storage_account = true. Give storage you bring its identity where you create it."
  }

  validation {
    condition     = alltrue([for a in values(var.logic_apps) : !a.grant_app_insights_metrics_publisher || a.app_insights_id != null])
    error_message = "grant_app_insights_metrics_publisher = true needs app_insights_id: the Monitoring Metrics Publisher grant is scoped to that Application Insights resource."
  }

  validation {
    condition = alltrue([
      for a in values(var.logic_apps) :
      !(a.grant_app_insights_metrics_publisher || a.app_insights_metrics_publisher_granted) || a.identity == null || strcontains(try(a.identity.type, ""), "SystemAssigned")
    ])
    error_message = "grant_app_insights_metrics_publisher and app_insights_metrics_publisher_granted use the app's system-assigned identity, which identity turns off here. With only user-assigned identities, grant Monitoring Metrics Publisher and set APPLICATIONINSIGHTS_AUTHENTICATION_STRING (Authorization=AAD;ClientId=<client id>) in app_settings yourself."
  }

  validation {
    condition = alltrue([
      for a in values(var.logic_apps) :
      try(a.site_config.cors, null) == null ? true : !(coalesce(a.site_config.cors.support_credentials, false) && contains(coalesce(a.site_config.cors.allowed_origins, []), "*"))
    ])
    error_message = "CORS cannot combine support_credentials = true with a wildcard allowed origin."
  }

  validation {
    condition     = alltrue([for a in values(var.logic_apps) : try(a.site_config.public_network_access_enabled, null) == null])
    error_message = "site_config.public_network_access_enabled was removed in 5.0.0 (azurerm 5): set public_network_access = \"Enabled\" or \"Disabled\" on the app instead."
  }

  validation {
    condition     = alltrue([for a in values(var.logic_apps) : contains(["Required", "Optional", "OptionalInteractiveUser"], a.client_certificate_mode)])
    error_message = "client_certificate_mode must be Required, Optional or OptionalInteractiveUser."
  }

  validation {
    condition = alltrue([
      for a in values(var.logic_apps) : alltrue([
        for v in [try(a.site_config.min_tls_version, null), try(a.site_config.scm_min_tls_version, null)] :
        !contains(["1.0", "1.1"], coalesce(v, "-"))
      ])
    ])
    error_message = "site_config.min_tls_version and scm_min_tls_version no longer accept 1.0 or 1.1 (azurerm 5): use 1.2 or 1.3."
  }

  # App Service answers 400 (IpSecurityRestriction.Description) to a longer description or one with
  # either character, and only when the app is created, which on a new App Service Environment is
  # half an hour into the apply. Microsoft Learn documents neither rule.
  validation {
    condition = alltrue(flatten([
      for a in values(var.logic_apps) : [
        for r in concat(coalesce(try(a.site_config.ip_restrictions, null), []), coalesce(try(a.site_config.scm_ip_restrictions, null), [])) :
        r.description == null ? true : (length(r.description) <= 64 && !strcontains(r.description, ",") && !strcontains(r.description, ";"))
      ]
    ]))
    error_message = "The description of an access restriction (site_config.ip_restrictions and scm_ip_restrictions) must be 64 characters or fewer, with no comma or semicolon: App Service refuses the app otherwise."
  }
}

variable "resource_group_id" {
  description = "Id of the resource group the apps live in; the module parses the name from it."
  type        = string
}

variable "service_plans" {
  description = <<-DESC
    App service plans keyed by name, shareable by multiple apps via service_plan_key. sku_name
    defaults to WS1 (Workflow Standard). Apps that reference no plan get their own WS1 plan.
    For an App Service Environment v3, use an Isolated v2 SKU (I1v2 and up) with
    app_service_environment_id; Workflow Standard SKUs take no environment id.
  DESC
  type = map(object({
    os_type                      = optional(string, "Windows")
    sku_name                     = optional(string, "WS1")
    app_service_environment_id   = optional(string)
    maximum_elastic_worker_count = optional(number)
    zone_balancing_enabled       = optional(bool)
    tags                         = optional(map(string))
  }))
  default = {}

  validation {
    condition = alltrue([
      for p in values(var.service_plans) : !can(regex("^I[0-9]", p.sku_name)) || p.app_service_environment_id != null
    ])
    error_message = "An Isolated SKU (I1v2 to I6v2, or the memory-optimised I1mv2 to I5mv2) runs only on an App Service Environment v3: set app_service_environment_id."
  }

  validation {
    condition = alltrue([
      for p in values(var.service_plans) : p.app_service_environment_id == null || can(regex("^I[1-6]m?v2$", p.sku_name))
    ])
    error_message = "A plan on an App Service Environment v3 needs an Isolated v2 SKU (I1v2 to I6v2, or I1mv2 to I5mv2). Workflow Standard (WS1, WS2, WS3) runs in the multi-tenant service and takes no app_service_environment_id."
  }
}

variable "tags" {
  description = "Tags applied to all resources; per-app and per-plan tags override these."
  type        = map(string)
  default     = {}
}
