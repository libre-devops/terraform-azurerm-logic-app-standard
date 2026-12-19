<!--
  Keep the title and badges OUTSIDE the centered <div>: the Terraform Registry's markdown renderer
  does not parse markdown inside an HTML block, so a # heading or [![badge]] in the div renders as
  literal text on the registry. Only the logo (HTML) goes in the div.
-->
<div align="center">
  <a href="https://libredevops.org">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://libredevops.org/assets/libre-devops-white.png">
      <img alt="Libre DevOps" src="https://libredevops.org/assets/libre-devops-black.png" width="300">
    </picture>
  </a>
</div>

# Terraform Azure Logic App Standard

Terraform module for Azure Logic App Standard, in the Libre DevOps style: fast to get going,
secure by default, flexible when it matters. A Logic App Standard is a Functions-host app under
the hood, so this module is built on everything the linux/windows function app modules learned.

[![CI](https://github.com/libre-devops/terraform-azurerm-logic-app-standard/actions/workflows/ci.yml/badge.svg)](https://github.com/libre-devops/terraform-azurerm-logic-app-standard/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/libre-devops/terraform-azurerm-logic-app-standard?sort=semver&label=release)](https://github.com/libre-devops/terraform-azurerm-logic-app-standard/releases/latest)
[![Terraform Registry](https://img.shields.io/badge/registry-libre--devops-7B42BC?logo=terraform&logoColor=white)](https://registry.terraform.io/namespaces/libre-devops)
[![License](https://img.shields.io/github/license/libre-devops/terraform-azurerm-logic-app-standard)](./LICENSE)

---

## Overview

```hcl
module "logic_app_standard" {
  source  = "libre-devops/logic-app-standard/azurerm"
  version = "~> 5.2"

  resource_group_id = module.rg.ids["rg-ldo-uks-dev-001"]
  location          = "uksouth"
  tags              = module.tags.tags

  logic_apps = {
    "logic-ldo-uks-dev-001" = {
      storage_key_vault_id = module.key_vault.ids["kv-ldo-uks-dev-001"]
    }
  }
}
```

That entry gets a dedicated WS1 (Workflow Standard) plan, a hardened storage account whose
connection string goes into your Key Vault (the app reads it by Key Vault reference, so no key
sits in its app settings), a system-assigned identity, and secure defaults the provider does not
give you: `https_only`, and FTP and SCM basic-auth publishing OFF. Every default has an explicit
override.

- **Apps as a map, plans as a map.** Multiple apps share a plan via `service_plan_key`,
  `service_plan_id` brings your own, `app_service_environment_id` with an Isolated v2 SKU places a
  plan on an App Service Environment v3 (validated both ways), and an app that references no plan
  gets its own WS1 automatically.
- **Storage: keys on, but never in app settings.** `azurerm_logic_app_standard` only takes a
  storage account name AND access key, or a Key Vault secret holding the connection string, so
  the account keeps shared keys on (see [Keyless host storage](#keyless-host-storage-is-not-available-here)
  for why). By default the module writes the created account's connection string to the vault in
  `storage_key_vault_id` and the app reads it by reference; see
  [Storage connection string in Key Vault](#storage-connection-string-in-key-vault). Every other
  hardening setting is on: TLS 1.2, HTTPS only, no anonymous access, infrastructure encryption,
  Entra ID as the portal default, no local users, copies only within the tenant, no cross-tenant
  replication. Or bring your own name and key, or your own Key Vault secret
  (`storage_key_vault_secret_id`). The content share name (`storage_account_share_name`) is yours
  to set.
- **Private storage.** `private_storage = true` takes the created account off the public
  network, creates the content share the platform cannot create there, routes the content share
  and all outbound traffic through the app's VNet integration (on an App Service Environment v3
  the ASE does that itself), and hands you the four storage private endpoint connections for the
  private-endpoint module. See [Private networking](#private-networking).
- **A storage identity by default.** The created storage account gets a system-assigned identity
  of its own, separate from the app's, so it can sit in a network security perimeter, which needs
  a managed identity on the resources in it. `storage_account_identity` takes the same shape as
  `identity`: `{ type = "None" }` for none, or user-assigned identities.
- **System identity by default.** Every app gets a system-assigned identity unless you set
  `identity` (user-assigned, both, or `{ type = "None" }`), so the workflows module's managed API
  connections with `ManagedServiceIdentity` auth work without extra wiring.
- **Application Insights.** `app_insights_connection_string` becomes the app setting, and with
  `grant_app_insights_metrics_publisher` plus `app_insights_id` the module grants Monitoring
  Metrics Publisher to the system identity and turns on Entra ID ingestion.
- **The full site_config.** always_on (on by default for apps on an Isolated v2 plan from
  `service_plans`, see [App Service Environment v3](#app-service-environment-v3)), the elastic
  scale knobs (app_scale_limit, pre_warmed_instance_count, elastic_instance_minimum), the .NET and
  Linux runtime versions, TLS floors, health check, CORS, and IP restrictions (with their
  forwarded-header matchers) on both the app and the SCM site.
- **Identity, connection strings, and VNet.** System or user assigned identity,
  key_vault_reference_identity_id, connection strings, virtual_network_subnet_id, and
  vnet_content_share_enabled are all exposed, plus the extension bundle and Functions runtime
  version.

## Storage connection string in Key Vault

For a storage account the module creates, the default (`storage_connection_string_in_key_vault =
true`) keeps the account key out of the app's settings:

1. The module writes the account's connection string to the vault in `storage_key_vault_id`, as
   the secret `<app name>-storage-connection-string`. It writes through Azure Resource Manager
   (`PUT Microsoft.KeyVault/vaults/secrets`), not the vault's data plane. Learn's Key Vault
   [network security](https://learn.microsoft.com/azure/key-vault/general/network-security) page:
   "Control plane operations are not subject to the restrictions specified in firewall rules. This
   includes deployment of secrets or keys through ARM templates". So the vault can have public
   network access off or sit in a network security perimeter, and whatever runs Terraform needs no
   network path to it and no Key Vault data role: the `Microsoft.KeyVault/vaults/secrets/write`
   action, which Contributor and Key Vault Contributor hold, is enough.
2. It creates a user-assigned identity per app (`id-<app name>-kv-reference`), grants it **Key
   Vault Secrets User** on that one secret, and waits 180 seconds for the grant to land. Learn
   ([Key Vault references](https://learn.microsoft.com/azure/app-service/app-service-key-vault-references#access-vaults-with-a-user-assigned-identity)):
   "Some apps need to refer to secrets at creation time, when a system-assigned identity isn't
   available yet. In these cases, create a user-assigned identity, and give it access to the vault
   in advance." The provider writes the reference into the app as it creates it, so this is such
   an app. The identity is added to the app's identities (the system-assigned one stays) and set
   as `key_vault_reference_identity_id`. In azurerm 5.16.0 that argument only takes a
   user-assigned identity id; left unset, Azure uses the system-assigned identity.
3. It gives the app the secret's versionless URI as `storage_key_vault_secret_id`, so the provider
   writes `AzureWebJobsStorage` and `WEBSITE_CONTENTAZUREFILECONNECTIONSTRING` as Key Vault
   references. Learn ("Considerations for Azure Files mounting") says the content share validation
   cannot resolve a reference, so the module sets `WEBSITE_SKIP_CONTENTSHARE_VALIDATION = 1` and
   creates the content share itself, which the platform then no longer does.

The vault must be RBAC-enabled (the keyvault module's default) and reachable from the app. An app
on an App Service Environment v3 reaches it through a private endpoint in the ASE's VNet, using the
DNS the VNet is configured with (Learn: in an ASE "All of the inbound and outbound application
traffic is inside the virtual network"), so no route-all setting is involved; an app with regional
VNet integration does the same through its integration subnet. Pass the vault's private endpoint id
in `app_dependency_ids` so the app waits for it. An app with neither can only reach the vault's
public endpoint.

A key rotation changes the connection string, which writes a new secret version on the next apply;
App Service picks it up within 24 hours, or at once on any configuration change. The ARM secrets API
has no delete, so destroying an app leaves its secret in the vault, holding the key of an account
that is gone: delete it with the vault or by hand.

To use your own identity, set `key_vault_reference_identity_id` (listed in `identity` and granted Key
Vault Secrets User before the app is created, for example at vault scope); the module then creates
no identity, grant or wait. `storage_connection_string_in_key_vault = false` keeps the connection
string in app settings, as 5.1.x did. The minimal and complete examples do that, because a public
app without a VNet could only reach a vault that takes public traffic.

## Private networking

Microsoft documents two ways to put a Standard app on storage behind private endpoints. The portal
route needs public access on the storage account while the app is created. The template route does
not: the account denies public traffic from the start, the content share is created up front, and
the app is created already integrated with the VNet. `private_storage` is the template route.

What the module does for an app with `private_storage = true`:

- the created storage account gets `public_network_access = "Disabled"` and network rules that deny
  by default with the `AzureServices` bypass;
- the content share is created through the management plane (`azurerm_storage_share` by
  `storage_account_id`), named `<app name>-content` (the provider's own default) unless
  `storage_account_share_name` says otherwise, because the platform only creates the share on an
  account it can reach;
- with `virtual_network_subnet_id` (regional VNet integration), `vnet_content_share_enabled` and
  `site_config.vnet_route_all_enabled` default to `true` (for an app on an App Service Environment
  v3, see below);
- `storage_private_endpoint_connections` gives one connection per storage service (blob, file,
  queue and table) to feed to the private-endpoint module, whose zone table picks the
  `privatelink.<service>.core.windows.net` zone for each.

What you provide, in this order (the [`private` example](./examples/private) builds all of it,
with the vault for the storage connection string):

1. A VNet with an integration subnet delegated to `Microsoft.Web/serverFarms`, and a subnet for the
   private endpoints. NSGs and route tables must allow TCP 443 and 445 from the integration subnet
   to the endpoints. With route-all on, the integration subnet also needs an egress (a NAT gateway
   or a route to a firewall) for anything on the internet the workflows call.
2. The private DNS zones `privatelink.blob`, `.file`, `.queue` and `.table.core.windows.net`,
   `privatelink.vaultcore.azure.net` for the vault (and `privatelink.azurewebsites.net` for an
   inbound endpoint), linked to the VNet. With your own DNS servers, set `WEBSITE_DNS_SERVER` in
   `app_settings`.
3. The app: `private_storage = true` and `virtual_network_subnet_id`. Set
   `public_network_access = "Disabled"` too if the app should take traffic only through its own
   private endpoint (subresource `sites`).
4. The four storage private endpoints from `storage_private_endpoint_connections`, the vault's
   private endpoint (subresource `vault`), and their ids (with the DNS zone link ids) in
   `app_dependency_ids`, so the app is created only once its storage and vault resolve. That input is only for ordering, and it must not depend on this module's
   logic app outputs: give the app's inbound endpoint its own private-endpoint module call.

```hcl
module "logic_app_standard" {
  source  = "libre-devops/logic-app-standard/azurerm"
  version = "~> 5.1"

  resource_group_id = module.rg.ids["rg-ldo-uks-prd-001"]
  location          = "uksouth"
  tags              = module.tags.tags

  logic_apps = {
    "logic-ldo-uks-prd-001" = {
      private_storage           = true
      virtual_network_subnet_id = module.network.subnet_ids["snet-logic-ldo-uks-prd-001"]
      public_network_access     = "Disabled"
      storage_key_vault_id      = module.key_vault.ids["kv-ldo-uks-prd-001"]
    }
  }

  app_dependency_ids = concat(
    values(module.storage_private_endpoints.ids),
    values(module.key_vault_private_endpoint.ids),
  )
}

module "storage_private_endpoints" {
  source  = "libre-devops/private-endpoint/azurerm"
  version = "~> 5.1"

  resource_group_id = module.rg.ids["rg-ldo-uks-prd-001"]
  location          = "uksouth"
  tags              = module.tags.tags

  # The hub resource group that holds the privatelink zones.
  private_dns_zone_resource_group_id = module.hub_rg.ids["rg-dns-hub-prd-001"]

  private_endpoints = {
    for k, connection in module.logic_app_standard.storage_private_endpoint_connections : k => {
      subnet_id                  = module.network.subnet_ids["snet-pep-ldo-uks-prd-001"]
      auto_dns_zone_group        = true
      private_service_connection = connection
    }
  }
}
```

Things that do not change behind private endpoints:

- **Storage keys stay on.** The provider always writes `AzureWebJobsStorage` and
  `WEBSITE_CONTENTAZUREFILECONNECTIONSTRING` from the account key, as connection strings or Key
  Vault references to one, and Azure Files content shares do not support managed identity.
  Disabling shared key access breaks the app. Learn does not support it on Workflow Standard plans
  at all; on an App Service Environment v3 it does, but not through this provider (see below).
- **Nothing here needs a network path from the runner.** The account, the share and the Key Vault
  secret are created through the management plane. Deploying workflow content is another matter: the
  [workflows module](https://registry.terraform.io/modules/libre-devops/logic-app-standard-workflows/azapi)
  uploads its package to blob storage from wherever Terraform runs, and the app fetches it through
  its own VNet integration, so read its README before you lock down the package account.

Bringing your own private storage: create the share yourself, set `storage_account_share_name` to
it and `vnet_content_share_enabled = true`, and follow steps 1, 2 and 4 against your account.
`private_storage` only applies to storage the module creates.

With `storage_key_vault_secret_id`, the platform cannot resolve the Key Vault reference while it
validates the content share, so the module sets `WEBSITE_SKIP_CONTENTSHARE_VALIDATION = 1` and the
share has to exist beforehand (`storage_account_share_name` is required). The app reads the secret
the moment it is created, before a system-assigned identity could be granted anything, so the
module also requires `key_vault_reference_identity_id`: a user-assigned identity, listed in
`identity`, that already has Key Vault Secrets User on the vault.

### App Service Environment v3

An app on an App Service Environment v3 is already inside the ASE's VNet, so it takes no
`virtual_network_subnet_id`; the ASE subnet needs the same DNS and routes to the storage private
endpoints. Plans on an ASE need an Isolated v2 SKU, which the module validates. Two settings
follow from that:

- **Content share routing and route-all as Azure reports them.** Azure reports
  `vnet_content_share_enabled = true` and the app setting `WEBSITE_VNET_ROUTE_ALL = 1` for an app on
  an ASE, whether or not they are sent, so the module sends both for an app on an Isolated v2 plan
  from `service_plans`, with or without `private_storage`. Without them every plan after the
  create shows an in-place update that removes them, and applying it restarts the app and changes
  nothing. Your own `vnet_content_share_enabled` (`false` included) and your own
  `WEBSITE_VNET_ROUTE_ALL` app setting win. A plan brought with `service_plan_id` cannot be
  inspected: set the two yourself. `site_config.vnet_route_all_enabled` stays unset: it routes
  through regional VNet integration, which an ASE app does not have (set it yourself if you join an
  app to an ASE alternate subnet, which is regional integration and takes
  `virtual_network_subnet_id`).
- **Always On.** An Isolated v2 plan is a dedicated App Service plan, where the Functions host goes
  idle after a few minutes without HTTP traffic and only an HTTP request wakes it, so a Recurrence
  trigger stops firing. `site_config.always_on` defaults to `true` for an app on an Isolated v2
  plan from `service_plans`. A plan brought with `service_plan_id` cannot be inspected: set
  `site_config = { always_on = true }` yourself.

An ASE is billed by the hour whether or not anything runs on it, so the private example stays on
WS1; the ASE variant (with the ASE from the app-service-environment module) changes only the plan
and drops the subnet. The
[workflows module's `private-ase` example](https://github.com/libre-devops/terraform-azapi-logic-app-standard-workflows/tree/main/examples/private-ase)
builds the whole thing, ASE and DNS included:

```hcl
module "logic_app_standard" {
  source  = "libre-devops/logic-app-standard/azurerm"
  version = "~> 5.1"

  resource_group_id = module.rg.ids["rg-ldo-uks-prd-001"]
  location          = "uksouth"
  tags              = module.tags.tags

  service_plans = {
    "asp-ase-ldo-uks-prd-001" = {
      sku_name                   = "I1v2"
      app_service_environment_id = module.app_service_environment.ids["ase-ldo-uks-prd-001"]
    }
  }

  logic_apps = {
    "logic-ldo-uks-prd-001" = {
      service_plan_key     = "asp-ase-ldo-uks-prd-001"
      private_storage      = true
      storage_key_vault_id = module.key_vault.ids["kv-ldo-uks-prd-001"]
    }
  }

  app_dependency_ids = concat(
    values(module.storage_private_endpoints.ids),
    values(module.key_vault_private_endpoint.ids),
  )
}
```

### Keyless host storage is not available here

Learn allows a Standard app on an App Service Environment v3 to reach its host storage with a
managed identity and then to turn shared key access off
([Set up managed identity access to your storage account](https://learn.microsoft.com/azure/logic-apps/create-single-tenant-workflows-azure-portal#set-up-managed-identity-access-to-your-storage-account)):
"Currently, you can't disable storage account key access for Standard logic apps that use the
Workflow Service Plan hosting option. However, if your logic app uses the App Service Environment
v3 hosting option, you can disable storage account key access after you finish the steps to set up
managed identity authentication." Those steps use a user-assigned identity holding Storage Account
Contributor, Storage Blob Data Owner, Storage Queue Data Contributor and Storage Table Data
Contributor on the account, the app settings `AzureWebJobsStorage__managedIdentityResourceId`,
`__blobServiceUri`, `__queueServiceUri`, `__tableServiceUri` and `__credential = managedIdentity`,
and no `AzureWebJobsStorage`. On a dedicated plan, which an ASE is, the Azure Files content share
(`WEBSITE_CONTENTSHARE` and `WEBSITE_CONTENTAZUREFILECONNECTIONSTRING`) is not needed either
(Learn's Functions app settings reference: "It's not required for Dedicated plan apps").

`azurerm_logic_app_standard` (azurerm 5.16.0) cannot express that. It requires exactly one of
`storage_account_name` (with its access key) or `storage_key_vault_secret_id`, and always writes
`AzureWebJobsStorage`, `WEBSITE_CONTENTAZUREFILECONNECTIONSTRING` and `WEBSITE_CONTENTSHARE` itself,
from that key or as a reference to a connection string. The Functions host takes a connection
string in `AzureWebJobsStorage` ahead of the `__` identity settings, so adding those changes nothing
(hashicorp/terraform-provider-azurerm#25419, "deployment without using Storage account key", was
closed as not planned). So the module keeps keys on and keeps the key in Key Vault. Keyless runtime
storage needs the site built with `azapi_resource` (`Microsoft.Web/sites`, kind
`functionapp,workflowapp`) and its own app settings; the workflows module deploys into any Standard
site.

## Upgrading from 5.2.1 to 5.2.2

5.2.2 adds one check to the plan and changes nothing in Azure.

- **Access restriction descriptions.** App Service refuses an app whose access restriction
  description is longer than 64 characters or contains a comma or a semicolon (400,
  `IpSecurityRestriction.Description`), and Microsoft Learn documents neither rule. The refusal
  comes when the app is created, which on a new App Service Environment is half an hour into the
  apply. The plan now refuses such a `description` in `site_config.ip_restrictions` and
  `site_config.scm_ip_restrictions`. A description App Service already accepted is within both
  rules, so an existing app plans no change.

## Upgrading from 5.2.0 to 5.2.1

5.2.1 changes two defaults for apps on an App Service Environment v3, so that they stop showing an
in-place update on every plan. Apps on Workflow Standard plans, and apps on a plan brought with
`service_plan_id`, plan no change.

- **`vnet_content_share_enabled` and `WEBSITE_VNET_ROUTE_ALL` on an ASE.** Azure reports
  `vnet_content_share_enabled = true` and the app setting `WEBSITE_VNET_ROUTE_ALL = 1` for an app
  on an ASE, and 5.2.0 left both unset there, so every plan after the create showed an in-place
  update removing them; applying it restarted the app and changed nothing. An app on an Isolated v2
  plan from `service_plans` now gets both. The state already holds them, so the plan shows no
  change for these apps and nothing changes in Azure.
- **Values set by hand can go.** If you set `vnet_content_share_enabled = true` and
  `WEBSITE_VNET_ROUTE_ALL = "1"` yourself to keep the plan clean, you can remove them. Your own
  values still win, `vnet_content_share_enabled = false` included.

## Upgrading from 5.1.2 to 5.2.0

5.2.0 keeps the created storage account's key out of the app's settings by default, hardens that
account, and gives it an identity of its own.

- **The storage connection string goes to Key Vault, and the plan fails until you choose.** For an
  app with created storage (the default), the module now writes the connection string to the
  vault in `storage_key_vault_id` and the app reads it by Key Vault reference (see
  [Storage connection string in Key Vault](#storage-connection-string-in-key-vault)). A call that
  sets neither `storage_key_vault_id` nor the opt-out fails the plan with a message naming both.
  To keep 5.1.x behaviour, opt out on each app:

  ```hcl
  logic_apps = {
    "logic-ldo-uks-prd-001" = {
      storage_connection_string_in_key_vault = false
    }
  }
  ```

  With `storage_key_vault_id`, the plan adds per app the secret write
  (`azapi_resource_action.storage_connection_string`), the identity
  (`azurerm_user_assigned_identity.key_vault_reference`), its Key Vault Secrets User grant, a 180
  second wait, and the content share, and updates the app in place: the user-assigned identity is
  added (`identity` becomes `"SystemAssigned, UserAssigned"`; the system-assigned identity and its
  principal id stay), `key_vault_reference_identity_id` is set, `AzureWebJobsStorage` and
  `WEBSITE_CONTENTAZUREFILECONNECTIONSTRING` become Key Vault references, and
  `WEBSITE_SKIP_CONTENTSHARE_VALIDATION = 1` is added. The app restarts. An app with
  `private_storage` already has its share in state. An app without it has the share the platform
  created, which the module now manages: import it in the calling configuration before applying,
  or the create fails with "already exists":

  ```hcl
  import {
    to = module.logic_app_standard.azurerm_storage_share.this["logic-ldo-uks-prd-001"]
    id = "/subscriptions/<subscription id>/resourceGroups/rg-ldo-uks-prd-001/providers/Microsoft.Storage/storageAccounts/<account>/fileServices/default/shares/logic-ldo-uks-prd-001-content"
  }
  ```

  The module now also needs the `Azure/azapi` (`>= 2.11.0, < 3.0.0`, for the write-only `sensitive_body` that keeps the connection string out of state) and `hashicorp/time`
  providers, which `terraform init -upgrade` installs; configure azapi to sign in the way azurerm
  does (for example `provider "azapi" { use_oidc = true }`). Switching an app back to the opt-out
  later is not clean: the Azure API cannot unset an app's Key Vault reference identity
  (Azure/azure-rest-api-specs#37553), so azurerm 5.16.0 replaces an app whose identity is purely
  `UserAssigned`, and for any other app sends no change, leaving the old identity set and in the
  plan. Read the plan before applying a switch back.
- **Runtime storage hardening.** Every created storage account gets
  `default_to_oauth_authentication = true`, `local_user_enabled = false`, `allowed_copy_scope =
  "AAD"` and `cross_tenant_replication_enabled = false`, and `shared_access_key_enabled = true` is
  now set explicitly. The plan shows an in-place update of each account; none of these touch the
  key the app uses.

- **A system-assigned identity on every module-created storage account, by default.** Learn's
  [Transition to a network security perimeter](https://learn.microsoft.com/azure/private-link/network-security-perimeter-transition)
  says "Managed identity needs to be assigned on resources for perimeter access", and the portal
  warns that only managed identity authenticated requests are allowed between resources in a
  perimeter. The runtime accounts had no identity and the module offered no way to give them one
  (found while putting the runtime accounts of the workflows module's `private-ase` example in a
  perimeter). The plan shows an in-place update of each module-created storage account that adds
  the identity; the account is not replaced. To keep an account without one, set
  `storage_account_identity = { type = "None" }` on the app. This is the storage account's
  identity: the app's own `identity` is unchanged, and storage you bring
  (`create_storage_account = false`) is left as it is (setting `storage_account_identity` for it
  fails the plan).

## Upgrading from 5.1.1 to 5.1.2

5.1.2 sets one app setting the platform requires and the provider never set.

- **`FUNCTIONS_WORKER_RUNTIME = "dotnet"` on every app, by default.** Learn lists it as required for
  Standard, with `dotnet` as the value "for all new and existing deployed Standard logic apps" (it
  used to be `node`). Without it, an app on an App Service Environment v3 never starts: the host
  fails with "Could not load type 'System.Runtime.InteropServices.OSPlatform'" while loading the
  workflow extension, and no workflow runs (found in the first live run of the workflows module's
  `private-ase` example). Apps on Workflow Standard plans ran without it, but the setting is
  required there too. The plan shows an in-place update that adds the setting, which restarts the
  app. A caller's own `FUNCTIONS_WORKER_RUNTIME`, in any case, replaces the module's, and
  `set_functions_worker_runtime = false` on an app leaves the setting out.

## Upgrading from 5.1.0 to 5.1.1

5.1.1 changes two defaults for apps on an App Service Environment v3. Apps on Workflow Standard
plans, and apps with `virtual_network_subnet_id`, plan no change.

- **Always On for Isolated v2 plans.** An app whose plan comes from `service_plans` with an
  Isolated v2 SKU now gets `site_config.always_on = true` unless it sets `always_on`. On 5.1.0 such
  an app had Always On off, so its host went idle a few minutes after the last HTTP request and its
  Recurrence and other non-HTTP triggers stopped. The plan shows an in-place update of the app. To
  keep it off, set `site_config = { always_on = false }`.
- **No regional VNet integration settings on an ASE.** A `private_storage` app without
  `virtual_network_subnet_id` (an app on an ASE v3) no longer gets `vnet_content_share_enabled` or
  `site_config.vnet_route_all_enabled` set to `true`: both route through regional VNet integration,
  which an ASE app does not have. The plan shows `vnet_content_share_enabled` going from `true` to
  unset, an in-place update; route-all is computed by the provider, so an existing app keeps the
  value it has and the plan shows nothing for it. An explicit `vnet_content_share_enabled = false`
  is now accepted on such an app; with `virtual_network_subnet_id` it is still refused.

## Upgrading from 5.0.x to 5.1.0

5.1.0 adds private storage, the Key Vault storage shape, the content share name, Application
Insights wiring and plan validations. A call that uses none of the new inputs plans these changes:

- **A system-assigned identity on every app that sets no `identity`.** An in-place update of the
  app (no replacement). To keep an app without one, set `identity = { type = "None" }`.
- **Storage account names for long app keys.** The derived name used to be the first 24
  characters of `st` plus the flattened key, which dropped the instance number, so
  `logic-orders-api-ldo-uks-prd-001` and `-002` both became `stlogicordersapildoukspr`. Names that
  fit are unchanged. A key whose derived name ran past 24 characters now keeps its trailing digits
  (`stlogicordersapildouk001`), which renames and therefore REPLACES that storage account, and the
  app's run history and state with it. To keep the existing account, pin the old name with
  `storage_account_name` before you upgrade (the `storage_account_names` output shows it).
- **Client certificates move from `Required` to `Optional`.** azurerm's default for
  `client_certificate_mode` is `Required`, and the provider turns client certificates on whenever a
  mode is set, so every 5.0.x app answered 403 to any call without a certificate on its public
  hostname: HTTP Request triggers, callback URLs and run output links (found in a live run on 18
  December 2026). 5.1.0 defaults to `Optional`, an in-place update of the app. To keep demanding a
  certificate, set `client_certificate_mode = "Required"` on the app.
- **New plan-time errors** for calls that would fail at apply: an Isolated SKU without
  `app_service_environment_id`, an `app_service_environment_id` with a non-Isolated v2 SKU (WS1,
  WS2, WS3), two apps on one storage account name, and an `identity.type` the provider does not
  know.

Nothing else moves: plan and app names, resource addresses, app settings, the storage account's
network settings and the content share name stay as 5.0.x left them. `site_config.public_network_access_enabled`
is still declared, only to fail the plan with a message naming `public_network_access`.

## Upgrading from 4.x

Version 5 of this module requires azurerm `>= 5.0.0, < 6.0.0`. azurerm 5 changed the logic app in
four ways that reach this module's inputs:

| 4.x | 5.x |
|-----|-----|
| `site_config.public_network_access_enabled = false` | `public_network_access = "Disabled"` on the app, as azurerm 5 removed the `site_config` argument |
| `site_config.min_tls_version` or `scm_min_tls_version` of `1.0` or `1.1` | `1.2` or `1.3`, the only values azurerm 5 accepts |
| `public_network_access` unset kept whatever Azure had | unset means `Enabled`, azurerm's new default |
| `client_certificate_mode` unset sent nothing | unset means `Required`, azurerm's new default and the API's own (5.1.0 changes this module's default to `Optional`) |

Terraform would normally drop an object key the type no longer declares without an error, so an
app still setting `site_config.public_network_access_enabled = false` would quietly plan with
public access on. The module therefore still declares the key, only to fail the plan with a
message naming `public_network_access` when it is set. The retired TLS versions fail the same way,
ahead of the provider's own error.

The two new defaults cannot be undone from here, because no input value means "keep what Azure
has". `Required` is the API's own default for the client certificate mode, so apps that left it
unset already ran with it. An app whose public access was turned off outside Terraform will show a
plan to turn it on: set `public_network_access = "Disabled"` to keep it off. azurerm 5 also checks
`app_service_plan_id` case-sensitively; ids from `azurerm_service_plan` or Azure are already in
the right case, but a hand-written id in the wrong case now fails the plan.

azurerm 5 registers no resource providers by default. The module's resources need `Microsoft.Web`
and `Microsoft.Storage`; list them in the provider's `resource_providers_to_register`, as the
examples do.

## Examples

- [`examples/minimal`](./examples/minimal) - one Logic App Standard on a dedicated plan, applied
  and destroyed in CI. A public app without a VNet, so it opts out of the Key Vault storage default.
- [`examples/complete`](./examples/complete) - a shared plan hosting an app with the
  system-assigned identity, Application Insights with Entra ID ingestion, always_on, a TLS 1.3
  floor, CORS, and a connection string. Opts out of the Key Vault storage default, like minimal.
- [`examples/private`](./examples/private) - private storage with blob, file, queue and table
  private endpoints, the storage connection string in a private key vault read through its own
  private endpoint, VNet integration, and an inbound private endpoint with public access off, on
  WS1. Validated in CI but not applied by the self-test.

## Security scan exceptions

This module is scanned with [Trivy](https://github.com/aquasecurity/trivy); HIGH and CRITICAL
findings fail the build. Any waiver is a deliberate, reviewed decision, never a way to quiet a
finding that should be fixed. Waivers live in [`.trivyignore.yaml`](./.trivyignore.yaml) (the
machine-applied source of truth, passed to Trivy with `--ignorefile`) and are mirrored in the table
below so the reason is auditable.

| Trivy ID | Resource | Finding | Justification |
|----------|----------|---------|---------------|
| AVD-AZU-0012 | module-created storage accounts | Storage network rules do not deny by default | Only without `private_storage`, deliberately. Logic App Standard reaches its storage from platform ranges, so IP allow-listing the app's outbound IPs is not a reliable lockdown, and deny-by-default without private endpoints breaks the app. The working lockdown is VNet integration plus private endpoints, which needs caller topology: `private_storage = true` turns public access off and denies by default once you provide it (the private example scans clean without this waiver). |

To add an exception: add an entry to `.trivyignore.yaml` (`id`, optional `paths` to scope it, and a
`statement` recording why), then add a matching row here. Where the finding is out of this module's
scope, point the justification at the Libre DevOps module that does address it (for example the
private-endpoint module). Both the file and this table are reviewed in the pull request.
