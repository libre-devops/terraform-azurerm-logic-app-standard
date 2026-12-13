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
  version = "~> 5.0"

  resource_group_id = module.rg.ids["rg-ldo-uks-dev-001"]
  location          = "uksouth"
  tags              = module.tags.tags

  logic_apps = {
    "logic-ldo-uks-dev-001" = {}
  }
}
```

That single entry gets a dedicated WS1 (Workflow Standard) plan, a storage account, and secure
defaults the provider does not give you: `https_only`, and FTP and SCM basic-auth publishing OFF.
Every default has an explicit override.

- **Apps as a map, plans as a map.** Multiple apps share a plan via `service_plan_key`,
  `service_plan_id` brings your own, `app_service_environment_id` places a plan on an ASE, and an
  app that references no plan gets its own WS1 automatically.
- **Storage, keys-on by design.** Unlike a keyless function app, Logic App Standard requires a
  storage account name AND access key, so the module creates a keys-on account (TLS 1.2 floor,
  infrastructure encryption) and feeds its key, or takes a bring-your-own name and key (a
  validation makes sure you provide both).
- **The full site_config.** always_on, the elastic scale knobs (app_scale_limit,
  pre_warmed_instance_count, elastic_instance_minimum), the .NET and Linux runtime versions, TLS
  floors, health check, CORS, and IP restrictions (with their forwarded-header matchers) on both
  the app and the SCM site.
- **Identity, connection strings, and VNet.** System or user assigned identity,
  key_vault_reference_identity_id, connection strings, virtual_network_subnet_id, and
  vnet_content_share_enabled are all exposed, plus the extension bundle and Functions runtime
  version.

## Upgrading from 4.x

Version 5 of this module requires azurerm `>= 5.0.0, < 6.0.0`. azurerm 5 changed the logic app in
four ways that reach this module's inputs:

| 4.x | 5.x |
|-----|-----|
| `site_config.public_network_access_enabled = false` | `public_network_access = "Disabled"` on the app, as azurerm 5 removed the `site_config` argument |
| `site_config.min_tls_version` or `scm_min_tls_version` of `1.0` or `1.1` | `1.2` or `1.3`, the only values azurerm 5 accepts |
| `public_network_access` unset kept whatever Azure had | unset means `Enabled`, azurerm's new default |
| `client_certificate_mode` unset sent nothing | unset means `Required`, azurerm's new default and the API's own |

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
  and destroyed in CI.
- [`examples/complete`](./examples/complete) - a shared plan hosting an app with a system-assigned
  identity, Application Insights wired through app settings, always_on, a TLS 1.3 floor, CORS, and
  a connection string.

## Security scan exceptions

This module is scanned with [Trivy](https://github.com/aquasecurity/trivy); HIGH and CRITICAL
findings fail the build. Any waiver is a deliberate, reviewed decision, never a way to quiet a
finding that should be fixed. Waivers live in [`.trivyignore.yaml`](./.trivyignore.yaml) (the
machine-applied source of truth, passed to Trivy with `--ignorefile`) and are mirrored in the table
below so the reason is auditable.

| Trivy ID | Resource | Finding | Justification |
|----------|----------|---------|---------------|
| AVD-AZU-0012 | module-created storage accounts | Storage network rules do not deny by default | The module's storage account carries no network rules by default, deliberately. Logic App Standard reaches its storage from platform ranges, so IP allow-listing the app's outbound IPs is not a reliable lockdown; the working lockdown is VNet integration plus service or private endpoints, which is caller topology and expressible through the app's virtual_network_subnet_id plus your own network rules on a brought-your-own storage account. |

To add an exception: add an entry to `.trivyignore.yaml` (`id`, optional `paths` to scope it, and a
`statement` recording why), then add a matching row here. Where the finding is out of this module's
scope, point the justification at the Libre DevOps module that does address it (for example the
private-endpoint module). Both the file and this table are reviewed in the pull request.
