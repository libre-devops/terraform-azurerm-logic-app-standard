# Tests for the module. azurerm is mocked (no credentials, no cloud):
#   terraform init -backend=false && terraform test

mock_provider "azurerm" {
  mock_resource "azurerm_storage_account" {
    defaults = {
      id                 = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.Storage/storageAccounts/stmock"
      primary_access_key = "bW9ja2tleQ=="
    }
  }

  mock_resource "azurerm_service_plan" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.Web/serverFarms/asp-mock"
    }
  }

  # The role assignment validates principal_id as a UUID, so the system identity needs one.
  mock_resource "azurerm_logic_app_standard" {
    defaults = {
      identity = {
        principal_id = "00000000-0000-0000-0000-00000000aaaa"
        tenant_id    = "00000000-0000-0000-0000-00000000bbbb"
      }
    }
  }
}

variables {
  resource_group_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001"
  location          = "uksouth"
  tags              = { Environment = "tst" }
}

# One app, nothing but a name: a dedicated WS1 plan, a created keys-on storage account, and the
# secure defaults (https_only, basic auth off).
run "fast_to_get_going" {
  command = apply

  variables {
    logic_apps = {
      "logic-ldo-uks-tst-01" = {}
    }
  }

  assert {
    condition     = azurerm_service_plan.auto["logic-ldo-uks-tst-01"].sku_name == "WS1"
    error_message = "An app with no plan reference should get a dedicated WS1 plan."
  }

  assert {
    condition     = azurerm_storage_account.this["logic-ldo-uks-tst-01"].shared_access_key_enabled != false
    error_message = "Logic App Standard storage must keep shared keys enabled."
  }

  assert {
    condition     = azurerm_logic_app_standard.this["logic-ldo-uks-tst-01"].storage_account_access_key != null
    error_message = "The created account's key should feed the app."
  }

  assert {
    condition     = azurerm_logic_app_standard.this["logic-ldo-uks-tst-01"].https_only == true
    error_message = "https_only should default true."
  }

  assert {
    condition     = azurerm_logic_app_standard.this["logic-ldo-uks-tst-01"].ftp_publish_basic_authentication_enabled == false && azurerm_logic_app_standard.this["logic-ldo-uks-tst-01"].scm_publish_basic_authentication_enabled == false
    error_message = "Basic-auth publishing should default off."
  }

  assert {
    condition     = azurerm_logic_app_standard.this["logic-ldo-uks-tst-01"].version == "~4"
    error_message = "The Functions runtime version should default to ~4."
  }

  assert {
    condition     = azurerm_logic_app_standard.this["logic-ldo-uks-tst-01"].identity[0].type == "SystemAssigned"
    error_message = "An app with no identity should get a system-assigned one."
  }

  assert {
    condition     = azurerm_storage_account.this["logic-ldo-uks-tst-01"].identity[0].type == "SystemAssigned"
    error_message = "The created storage account should get a system-assigned identity of its own, which a network security perimeter needs."
  }

  assert {
    condition     = azurerm_logic_app_standard.this["logic-ldo-uks-tst-01"].app_settings == tomap({ FUNCTIONS_WORKER_RUNTIME = "dotnet" })
    error_message = "With no App Insights or Key Vault inputs the module should add only FUNCTIONS_WORKER_RUNTIME = dotnet, which Learn lists as required for Standard."
  }

  assert {
    condition     = length(azurerm_storage_share.this) == 0 && azurerm_logic_app_standard.this["logic-ldo-uks-tst-01"].vnet_content_share_enabled == null
    error_message = "Without private_storage no share is created and the content share routing is left alone."
  }
}

# A shared plan, bring-your-own storage, an identity, connection strings, and site_config.
run "full_surface" {
  command = apply

  variables {
    service_plans = {
      "asp-shared-ldo-uks-tst-01" = { sku_name = "WS2" }
    }
    logic_apps = {
      "logic-a-ldo-uks-tst-01" = {
        service_plan_key = "asp-shared-ldo-uks-tst-01"

        create_storage_account     = false
        storage_account_name       = "stbrought"
        storage_account_access_key = "brought-key"

        identity = { type = "SystemAssigned" }

        connection_strings = [
          { name = "sql", type = "SQLAzure", value = "Server=..." }
        ]

        site_config = {
          always_on       = true
          min_tls_version = "1.3"
          cors = {
            allowed_origins = ["https://portal.azure.com"]
          }
        }
      }
    }
  }

  assert {
    condition     = azurerm_logic_app_standard.this["logic-a-ldo-uks-tst-01"].storage_account_name == "stbrought"
    error_message = "The brought storage account should be used."
  }

  assert {
    condition     = length(azurerm_storage_account.this) == 0
    error_message = "No storage account should be created when bringing your own."
  }

  assert {
    condition     = azurerm_logic_app_standard.this["logic-a-ldo-uks-tst-01"].identity[0].type == "SystemAssigned"
    error_message = "The identity should be attached."
  }
}

# azurerm defaults the mode to Required and turns client certificates on whenever a mode is set, so
# an app left on azurerm's default answers 403 to an HTTP trigger called without a certificate. The
# module defaults to Optional, and Required stays one setting away.
run "client_certificates_default_to_optional" {
  command = plan

  variables {
    logic_apps = {
      "logic-cert-ldo-uks-tst-01" = {}
      "logic-mtls-ldo-uks-tst-01" = { client_certificate_mode = "Required" }
    }
  }

  assert {
    condition     = azurerm_logic_app_standard.this["logic-cert-ldo-uks-tst-01"].client_certificate_mode == "Optional"
    error_message = "an app that sets no client_certificate_mode must get Optional, not azurerm's Required"
  }

  assert {
    condition     = azurerm_logic_app_standard.this["logic-mtls-ldo-uks-tst-01"].client_certificate_mode == "Required"
    error_message = "an explicit Required must reach the app"
  }
}

run "rejects_unknown_client_certificate_mode" {
  command = plan

  variables {
    logic_apps = {
      "logic-cert-ldo-uks-tst-01" = { client_certificate_mode = "Mandatory" }
    }
  }

  expect_failures = [var.logic_apps]
}

run "rejects_byo_storage_without_key" {
  command = plan

  variables {
    logic_apps = {
      "logic-bad-ldo-uks-tst-01" = {
        create_storage_account = false
        storage_account_name   = "stbrought"
      }
    }
  }

  expect_failures = [var.logic_apps]
}

run "rejects_two_plan_references" {
  command = plan

  variables {
    service_plans = { "asp-x-ldo-uks-tst-01" = {} }
    logic_apps = {
      "logic-bad-ldo-uks-tst-01" = {
        service_plan_key = "asp-x-ldo-uks-tst-01"
        service_plan_id  = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-x/providers/Microsoft.Web/serverFarms/asp-y"
      }
    }
  }

  expect_failures = [var.logic_apps]
}

run "rejects_cors_wildcard_with_credentials" {
  command = plan

  variables {
    logic_apps = {
      "logic-bad-ldo-uks-tst-01" = {
        site_config = {
          cors = {
            allowed_origins     = ["*"]
            support_credentials = true
          }
        }
      }
    }
  }

  expect_failures = [var.logic_apps]
}

# azurerm 5 moved public access from site_config.public_network_access_enabled to the app's
# public_network_access. The old key stays declared only so that a 4.x value fails the plan
# instead of being dropped without a word; the new input reaches the app.
run "rejects_removed_public_network_access_enabled" {
  command = plan

  variables {
    logic_apps = {
      "logic-bad-ldo-uks-tst-01" = {
        site_config = { public_network_access_enabled = false }
      }
    }
  }

  expect_failures = [var.logic_apps]
}

run "public_network_access_reaches_app" {
  command = plan

  variables {
    logic_apps = {
      "logic-priv-ldo-uks-tst-01" = {
        public_network_access = "Disabled"
      }
    }
  }

  assert {
    condition     = azurerm_logic_app_standard.this["logic-priv-ldo-uks-tst-01"].public_network_access == "Disabled"
    error_message = "public_network_access should reach the logic app."
  }
}

# azurerm 5 no longer accepts TLS 1.0 or 1.1 for either site; the module names the replacement
# before the provider's own error.
run "rejects_retired_min_tls_version" {
  command = plan

  variables {
    logic_apps = {
      "logic-bad-ldo-uks-tst-01" = {
        site_config = { min_tls_version = "1.1" }
      }
    }
  }

  expect_failures = [var.logic_apps]
}

run "rejects_retired_scm_min_tls_version" {
  command = plan

  variables {
    logic_apps = {
      "logic-bad-ldo-uks-tst-01" = {
        site_config = { scm_min_tls_version = "1.0" }
      }
    }
  }

  expect_failures = [var.logic_apps]
}

# identity = { type = "None" } is the way out of the system-assigned default.
run "identity_none_opts_out" {
  command = apply

  variables {
    logic_apps = {
      "logic-noid-ldo-uks-tst-01" = {
        identity = { type = "None" }
      }
    }
  }

  assert {
    condition     = length(azurerm_logic_app_standard.this["logic-noid-ldo-uks-tst-01"].identity) == 0
    error_message = "type None should leave the app without an identity."
  }
}

run "user_assigned_identity_passes_through" {
  command = apply

  variables {
    logic_apps = {
      "logic-uai-ldo-uks-tst-01" = {
        identity = {
          type         = "UserAssigned"
          identity_ids = ["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-ldo-uks-tst-01"]
        }
      }
    }
  }

  assert {
    condition     = azurerm_logic_app_standard.this["logic-uai-ldo-uks-tst-01"].identity[0].type == "UserAssigned"
    error_message = "A caller's identity should replace the system-assigned default."
  }
}

run "rejects_user_assigned_identity_without_ids" {
  command = plan

  variables {
    logic_apps = {
      "logic-bad-ldo-uks-tst-01" = {
        identity = { type = "SystemAssigned, UserAssigned" }
      }
    }
  }

  expect_failures = [var.logic_apps]
}

run "rejects_unknown_identity_type" {
  command = plan

  variables {
    logic_apps = {
      "logic-bad-ldo-uks-tst-01" = {
        identity = { type = "Managed" }
      }
    }
  }

  expect_failures = [var.logic_apps]
}

# The content share name reaches the app (WEBSITE_CONTENTSHARE); only private storage makes the
# module create the share itself.
run "storage_share_name_reaches_app" {
  command = apply

  variables {
    logic_apps = {
      "logic-share-ldo-uks-tst-01" = {
        storage_account_share_name = "logic-share-content"
      }
    }
  }

  assert {
    condition     = azurerm_logic_app_standard.this["logic-share-ldo-uks-tst-01"].storage_account_share_name == "logic-share-content"
    error_message = "storage_account_share_name should reach the app."
  }

  assert {
    condition     = length(azurerm_storage_share.this) == 0
    error_message = "Public storage needs no module-created share: the platform makes it."
  }
}

run "rejects_bad_share_name" {
  command = plan

  variables {
    logic_apps = {
      "logic-bad-ldo-uks-tst-01" = {
        storage_account_share_name = "Content--Share"
      }
    }
  }

  expect_failures = [var.logic_apps]
}

# The Key Vault shape: no name or key, the secret id, and the content share validation skipped
# because the platform cannot resolve the reference while it validates.
run "key_vault_secret_shape" {
  command = apply

  variables {
    logic_apps = {
      "logic-kv-ldo-uks-tst-01" = {
        create_storage_account          = false
        storage_key_vault_secret_id     = "https://kv-ldo-uks-tst-01.vault.azure.net/secrets/logic-storage"
        storage_account_share_name      = "logic-kv-content"
        key_vault_reference_identity_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-ldo-uks-tst-01"
        identity = {
          type         = "SystemAssigned, UserAssigned"
          identity_ids = ["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-ldo-uks-tst-01"]
        }
      }
    }
  }

  assert {
    condition = (
      azurerm_logic_app_standard.this["logic-kv-ldo-uks-tst-01"].storage_key_vault_secret_id == "https://kv-ldo-uks-tst-01.vault.azure.net/secrets/logic-storage" &&
      azurerm_logic_app_standard.this["logic-kv-ldo-uks-tst-01"].storage_account_name == null &&
      azurerm_logic_app_standard.this["logic-kv-ldo-uks-tst-01"].storage_account_access_key == null
    )
    error_message = "The Key Vault shape should pass the secret id and no account name or key."
  }

  assert {
    condition     = azurerm_logic_app_standard.this["logic-kv-ldo-uks-tst-01"].app_settings["WEBSITE_SKIP_CONTENTSHARE_VALIDATION"] == "1"
    error_message = "The content share validation should be skipped for a Key Vault connection string."
  }
}

run "rejects_key_vault_secret_with_account_name" {
  command = plan

  variables {
    logic_apps = {
      "logic-bad-ldo-uks-tst-01" = {
        create_storage_account          = false
        storage_account_name            = "stbrought"
        storage_key_vault_secret_id     = "https://kv-ldo-uks-tst-01.vault.azure.net/secrets/logic-storage"
        storage_account_share_name      = "logic-kv-content"
        key_vault_reference_identity_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-ldo-uks-tst-01"
      }
    }
  }

  expect_failures = [var.logic_apps]
}

run "rejects_key_vault_secret_without_reference_identity" {
  command = plan

  variables {
    logic_apps = {
      "logic-bad-ldo-uks-tst-01" = {
        create_storage_account      = false
        storage_key_vault_secret_id = "https://kv-ldo-uks-tst-01.vault.azure.net/secrets/logic-storage"
        storage_account_share_name  = "logic-kv-content"
      }
    }
  }

  expect_failures = [var.logic_apps]
}

# Private storage: public access off, deny by default, the share created up front, the content
# share and all outbound traffic routed through the VNet, and the four private endpoint
# connections the caller feeds to the private-endpoint module.
run "private_storage" {
  command = apply

  variables {
    logic_apps = {
      "logic-priv-ldo-uks-tst-01" = {
        private_storage           = true
        virtual_network_subnet_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.Network/virtualNetworks/vnet-ldo-uks-tst-01/subnets/snet-logic"
        public_network_access     = "Disabled"
      }
    }
  }

  assert {
    condition = (
      azurerm_storage_account.this["logic-priv-ldo-uks-tst-01"].public_network_access == "Disabled" &&
      azurerm_storage_account.this["logic-priv-ldo-uks-tst-01"].network_rules[0].default_action == "Deny" &&
      contains(azurerm_storage_account.this["logic-priv-ldo-uks-tst-01"].network_rules[0].bypass, "AzureServices")
    )
    error_message = "Private storage should turn public access off and deny by default with the AzureServices bypass."
  }

  assert {
    condition     = azurerm_storage_account.this["logic-priv-ldo-uks-tst-01"].shared_access_key_enabled != false
    error_message = "Private storage still keeps shared keys on: Workflow Standard needs them."
  }

  assert {
    condition = (
      azurerm_storage_share.this["logic-priv-ldo-uks-tst-01"].name == "logic-priv-ldo-uks-tst-01-content" &&
      azurerm_storage_share.this["logic-priv-ldo-uks-tst-01"].storage_account_id == azurerm_storage_account.this["logic-priv-ldo-uks-tst-01"].id &&
      azurerm_logic_app_standard.this["logic-priv-ldo-uks-tst-01"].storage_account_share_name == "logic-priv-ldo-uks-tst-01-content"
    )
    error_message = "The share should be created on the app's account under the provider's default name, and named on the app."
  }

  assert {
    condition = (
      azurerm_logic_app_standard.this["logic-priv-ldo-uks-tst-01"].vnet_content_share_enabled == true &&
      azurerm_logic_app_standard.this["logic-priv-ldo-uks-tst-01"].site_config[0].vnet_route_all_enabled == true
    )
    error_message = "Private storage should route the content share and all outbound traffic through the VNet."
  }

  assert {
    condition = (
      jsonencode(sort(keys(output.storage_private_endpoint_connections))) == jsonencode(["logic-priv-ldo-uks-tst-01-blob", "logic-priv-ldo-uks-tst-01-file", "logic-priv-ldo-uks-tst-01-queue", "logic-priv-ldo-uks-tst-01-table"]) &&
      output.storage_private_endpoint_connections["logic-priv-ldo-uks-tst-01-file"].subresource_names[0] == "file" &&
      output.storage_private_endpoint_connections["logic-priv-ldo-uks-tst-01-blob"].private_connection_resource_id == output.storage_account_ids["logic-priv-ldo-uks-tst-01"]
    )
    error_message = "The output should give one private endpoint connection per storage service, on the app's account."
  }

  assert {
    condition     = output.storage_share_names["logic-priv-ldo-uks-tst-01"] == "logic-priv-ldo-uks-tst-01-content"
    error_message = "storage_share_names should report the created share."
  }
}

# An explicit choice still wins inside private storage.
run "private_storage_keeps_an_explicit_route_all_off" {
  command = plan

  variables {
    logic_apps = {
      "logic-priv-ldo-uks-tst-01" = {
        private_storage            = true
        storage_account_share_name = "priv-content"
        virtual_network_subnet_id  = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.Network/virtualNetworks/vnet-ldo-uks-tst-01/subnets/snet-logic"
        site_config                = { vnet_route_all_enabled = false }
      }
    }
  }

  assert {
    condition = (
      azurerm_logic_app_standard.this["logic-priv-ldo-uks-tst-01"].site_config[0].vnet_route_all_enabled == false &&
      azurerm_storage_share.this["logic-priv-ldo-uks-tst-01"].name == "priv-content"
    )
    error_message = "A caller's route-all and share name should win over the private storage defaults."
  }
}

# On an App Service Environment v3 the app is already in the network: no integration subnet.
run "private_storage_on_an_ase_plan" {
  command = plan

  variables {
    service_plans = {
      "asp-ase-ldo-uks-tst-01" = {
        sku_name                   = "I1v2"
        app_service_environment_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.Web/hostingEnvironments/ase-ldo-uks-tst-01"
      }
    }
    logic_apps = {
      "logic-ase-ldo-uks-tst-01" = {
        service_plan_key = "asp-ase-ldo-uks-tst-01"
        private_storage  = true
      }
    }
  }

  assert {
    condition     = azurerm_service_plan.this["asp-ase-ldo-uks-tst-01"].sku_name == "I1v2" && length(azurerm_storage_share.this) == 1
    error_message = "A private-storage app on an ASE v3 plan should plan without an integration subnet."
  }

  assert {
    condition     = azurerm_logic_app_standard.this["logic-ase-ldo-uks-tst-01"].site_config[0].always_on == true
    error_message = "An app on an Isolated v2 (ASE v3) plan should default Always On, or its non-HTTP triggers stop when the host idles."
  }

  assert {
    condition     = azurerm_logic_app_standard.this["logic-ase-ldo-uks-tst-01"].vnet_content_share_enabled == null
    error_message = "An app on an ASE v3 has no regional VNet integration: private storage should not turn content share routing on."
  }
}

# Route-all is computed by the provider, so it is only readable after a (mocked) apply. The mock's
# false for an unset bool shows the module sent nothing; with a subnet the private_storage run
# above reads true.
run "private_storage_on_an_ase_plan_leaves_route_all_unset" {
  command = apply

  variables {
    service_plans = {
      "asp-ase-ldo-uks-tst-01" = {
        sku_name                   = "I1v2"
        app_service_environment_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.Web/hostingEnvironments/ase-ldo-uks-tst-01"
      }
    }
    logic_apps = {
      "logic-ase-ldo-uks-tst-01" = {
        service_plan_key = "asp-ase-ldo-uks-tst-01"
        private_storage  = true
      }
    }
  }

  assert {
    condition     = azurerm_logic_app_standard.this["logic-ase-ldo-uks-tst-01"].site_config[0].vnet_route_all_enabled != true
    error_message = "An app on an ASE v3 has no regional VNet integration: private storage should not turn route-all on."
  }
}

# A caller's Always On still wins on an Isolated plan, and a Workflow Standard app gets none.
run "always_on_follows_the_plan_unless_set" {
  command = plan

  variables {
    service_plans = {
      "asp-ase-ldo-uks-tst-01" = {
        sku_name                   = "I1v2"
        app_service_environment_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.Web/hostingEnvironments/ase-ldo-uks-tst-01"
      }
      "asp-ws-ldo-uks-tst-01" = {}
    }
    logic_apps = {
      "logic-ase-ldo-uks-tst-01" = {
        service_plan_key = "asp-ase-ldo-uks-tst-01"
        site_config      = { always_on = false }
      }
      "logic-ws-ldo-uks-tst-01" = {
        service_plan_key = "asp-ws-ldo-uks-tst-01"
      }
      "logic-auto-ldo-uks-tst-01" = {}
    }
  }

  assert {
    condition     = azurerm_logic_app_standard.this["logic-ase-ldo-uks-tst-01"].site_config[0].always_on == false
    error_message = "A caller's always_on should win over the Isolated plan default."
  }

  assert {
    condition = (
      azurerm_logic_app_standard.this["logic-ws-ldo-uks-tst-01"].site_config[0].always_on == null &&
      azurerm_logic_app_standard.this["logic-auto-ldo-uks-tst-01"].site_config[0].always_on == null
    )
    error_message = "Apps on Workflow Standard plans should leave always_on unset, as 5.1.0 did."
  }
}

# Content share routing is a regional VNet integration setting: on an ASE v3 an explicit false is
# allowed, with a subnet it is still refused (see rejects_private_storage_with_content_share_routing_off).
run "private_storage_on_an_ase_plan_accepts_content_share_routing_off" {
  command = plan

  variables {
    service_plans = {
      "asp-ase-ldo-uks-tst-01" = {
        sku_name                   = "I1v2"
        app_service_environment_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.Web/hostingEnvironments/ase-ldo-uks-tst-01"
      }
    }
    logic_apps = {
      "logic-ase-ldo-uks-tst-01" = {
        service_plan_key           = "asp-ase-ldo-uks-tst-01"
        private_storage            = true
        vnet_content_share_enabled = false
      }
    }
  }

  assert {
    condition     = azurerm_logic_app_standard.this["logic-ase-ldo-uks-tst-01"].vnet_content_share_enabled == false
    error_message = "An explicit vnet_content_share_enabled = false should be accepted on an ASE v3 plan."
  }
}

# A brought plan id cannot be inspected: the check warns rather than fails, as the plan may be
# on an App Service Environment v3.
run "warns_private_storage_on_a_brought_plan_without_a_subnet" {
  command = plan

  variables {
    logic_apps = {
      "logic-priv-ldo-uks-tst-01" = {
        service_plan_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.Web/serverFarms/asp-ase-ldo-uks-tst-01"
        private_storage = true
      }
    }
  }

  expect_failures = [check.private_storage_has_a_network_path]
}

run "rejects_private_storage_without_a_network_path" {
  command = plan

  variables {
    logic_apps = {
      "logic-bad-ldo-uks-tst-01" = { private_storage = true }
    }
  }

  expect_failures = [var.logic_apps]
}

run "rejects_private_storage_on_brought_storage" {
  command = plan

  variables {
    logic_apps = {
      "logic-bad-ldo-uks-tst-01" = {
        create_storage_account     = false
        storage_account_name       = "stbrought"
        storage_account_access_key = "brought-key"
        private_storage            = true
        virtual_network_subnet_id  = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.Network/virtualNetworks/vnet-ldo-uks-tst-01/subnets/snet-logic"
      }
    }
  }

  expect_failures = [var.logic_apps]
}

run "rejects_private_storage_with_content_share_routing_off" {
  command = plan

  variables {
    logic_apps = {
      "logic-bad-ldo-uks-tst-01" = {
        private_storage            = true
        vnet_content_share_enabled = false
        virtual_network_subnet_id  = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.Network/virtualNetworks/vnet-ldo-uks-tst-01/subnets/snet-logic"
      }
    }
  }

  expect_failures = [var.logic_apps]
}

# A 60-character app name plus -content is past the 63-character share name limit.
run "rejects_private_storage_with_an_over_long_derived_share_name" {
  command = plan

  variables {
    logic_apps = {
      "logic-a-very-long-application-name-for-ldo-uks-tst-0000000001" = {
        private_storage           = true
        storage_account_name      = "stlongldoukstst01"
        virtual_network_subnet_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.Network/virtualNetworks/vnet-ldo-uks-tst-01/subnets/snet-logic"
      }
    }
  }

  expect_failures = [var.logic_apps]
}

# Over-long keys are trimmed in the middle so the trailing instance number survives: -001 and
# -002 apps must not derive one storage account name.
run "storage_names_keep_the_instance_number" {
  command = plan

  variables {
    logic_apps = {
      "logic-orders-api-ldo-uks-prd-001" = {}
      "logic-orders-api-ldo-uks-prd-002" = {}
    }
  }

  assert {
    condition = (
      azurerm_storage_account.this["logic-orders-api-ldo-uks-prd-001"].name == "stlogicordersapildouk001" &&
      azurerm_storage_account.this["logic-orders-api-ldo-uks-prd-002"].name == "stlogicordersapildouk002"
    )
    error_message = "Trimmed names should keep the trailing instance number and stay within 24 characters."
  }
}

run "rejects_duplicate_storage_names" {
  command = plan

  variables {
    logic_apps = {
      "logic-orders-api-ldo-uks-prd-001" = {}
      "logic-other-ldo-uks-tst-01" = {
        storage_account_name = "stlogicordersapildouk001"
      }
    }
  }

  expect_failures = [azurerm_storage_account.this]
}

run "accepts_isolated_v2_on_an_ase" {
  command = plan

  variables {
    service_plans = {
      "asp-ase-ldo-uks-tst-01" = {
        sku_name                   = "I1mv2"
        app_service_environment_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.Web/hostingEnvironments/ase-ldo-uks-tst-01"
      }
    }
    logic_apps = {
      "logic-ase-ldo-uks-tst-01" = { service_plan_key = "asp-ase-ldo-uks-tst-01" }
    }
  }

  assert {
    condition     = azurerm_service_plan.this["asp-ase-ldo-uks-tst-01"].app_service_environment_id != null
    error_message = "An Isolated v2 plan should carry its App Service Environment id."
  }
}

run "rejects_isolated_sku_without_an_ase" {
  command = plan

  variables {
    service_plans = {
      "asp-bad-ldo-uks-tst-01" = { sku_name = "I2v2" }
    }
  }

  expect_failures = [var.service_plans]
}

run "rejects_workflow_standard_on_an_ase" {
  command = plan

  variables {
    service_plans = {
      "asp-bad-ldo-uks-tst-01" = {
        sku_name                   = "WS1"
        app_service_environment_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.Web/hostingEnvironments/ase-ldo-uks-tst-01"
      }
    }
  }

  expect_failures = [var.service_plans]
}

# App Insights: the connection string is an app setting (the logic app resource has no site_config
# field for it and reads the setting back unchanged), and the Entra ID auth string is set only
# with the Monitoring Metrics Publisher grant.
run "app_insights_wiring" {
  command = apply

  variables {
    logic_apps = {
      "logic-ai-ldo-uks-tst-01" = {
        app_insights_connection_string       = "InstrumentationKey=00000000-0000-0000-0000-000000000000;IngestionEndpoint=https://uksouth-1.in.applicationinsights.azure.com/"
        app_insights_id                      = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.Insights/components/appi-mock"
        grant_app_insights_metrics_publisher = true
      }
    }
  }

  assert {
    condition     = azurerm_logic_app_standard.this["logic-ai-ldo-uks-tst-01"].app_settings["APPLICATIONINSIGHTS_CONNECTION_STRING"] == "InstrumentationKey=00000000-0000-0000-0000-000000000000;IngestionEndpoint=https://uksouth-1.in.applicationinsights.azure.com/"
    error_message = "The connection string should be an app setting."
  }

  assert {
    condition     = azurerm_logic_app_standard.this["logic-ai-ldo-uks-tst-01"].app_settings["APPLICATIONINSIGHTS_AUTHENTICATION_STRING"] == "Authorization=AAD"
    error_message = "The system-identity Entra ID auth string should be set when the module grants the role."
  }

  assert {
    condition = (
      azurerm_role_assignment.app_insights["logic-ai-ldo-uks-tst-01"].role_definition_name == "Monitoring Metrics Publisher" &&
      azurerm_role_assignment.app_insights["logic-ai-ldo-uks-tst-01"].principal_id == azurerm_logic_app_standard.this["logic-ai-ldo-uks-tst-01"].identity[0].principal_id
    )
    error_message = "Monitoring Metrics Publisher should be granted to the app's system identity."
  }
}

run "app_insights_auth_string_needs_the_grant" {
  command = apply

  variables {
    logic_apps = {
      "logic-ai-ldo-uks-tst-01" = {
        app_insights_connection_string = "InstrumentationKey=00000000-0000-0000-0000-000000000000"
      }
    }
  }

  assert {
    condition = (
      !contains(keys(azurerm_logic_app_standard.this["logic-ai-ldo-uks-tst-01"].app_settings), "APPLICATIONINSIGHTS_AUTHENTICATION_STRING") &&
      azurerm_logic_app_standard.this["logic-ai-ldo-uks-tst-01"].app_settings["APPLICATIONINSIGHTS_CONNECTION_STRING"] == "InstrumentationKey=00000000-0000-0000-0000-000000000000" &&
      length(azurerm_role_assignment.app_insights) == 0
    )
    error_message = "Without the grant the connection string alone is wired and no role is granted."
  }
}

run "app_insights_auth_string_with_an_outside_grant" {
  command = apply

  variables {
    logic_apps = {
      "logic-ai-ldo-uks-tst-01" = {
        app_insights_connection_string         = "InstrumentationKey=00000000-0000-0000-0000-000000000000"
        app_insights_metrics_publisher_granted = true
      }
    }
  }

  assert {
    condition = (
      azurerm_logic_app_standard.this["logic-ai-ldo-uks-tst-01"].app_settings["APPLICATIONINSIGHTS_AUTHENTICATION_STRING"] == "Authorization=AAD" &&
      length(azurerm_role_assignment.app_insights) == 0
    )
    error_message = "The auth string should be set, and no role granted, when the caller says the role is granted."
  }
}

run "rejects_metrics_publisher_grant_without_app_insights_id" {
  command = plan

  variables {
    logic_apps = {
      "logic-bad-ldo-uks-tst-01" = {
        app_insights_connection_string       = "InstrumentationKey=00000000-0000-0000-0000-000000000000"
        grant_app_insights_metrics_publisher = true
      }
    }
  }

  expect_failures = [var.logic_apps]
}

run "rejects_metrics_publisher_grant_without_a_system_identity" {
  command = plan

  variables {
    logic_apps = {
      "logic-bad-ldo-uks-tst-01" = {
        app_insights_connection_string         = "InstrumentationKey=00000000-0000-0000-0000-000000000000"
        app_insights_metrics_publisher_granted = true
        identity                               = { type = "None" }
      }
    }
  }

  expect_failures = [var.logic_apps]
}

# A caller's setting replaces the module's of the same name in any case.
run "caller_setting_wins_in_any_case" {
  command = apply

  variables {
    logic_apps = {
      "logic-own-ldo-uks-tst-01" = {
        app_insights_connection_string = "InstrumentationKey=00000000-0000-0000-0000-000000000000"
        app_settings                   = { applicationinsights_connection_string = "InstrumentationKey=11111111-1111-1111-1111-111111111111" }
      }
    }
  }

  assert {
    condition = (
      jsonencode([for s in keys(azurerm_logic_app_standard.this["logic-own-ldo-uks-tst-01"].app_settings) : s if lower(s) == "applicationinsights_connection_string"]) == jsonencode(["applicationinsights_connection_string"]) &&
      azurerm_logic_app_standard.this["logic-own-ldo-uks-tst-01"].app_settings["applicationinsights_connection_string"] == "InstrumentationKey=11111111-1111-1111-1111-111111111111"
    )
    error_message = "A caller's setting should replace the module's of the same name in any case."
  }
}

# A caller's FUNCTIONS_WORKER_RUNTIME wins, whatever its case, and the module's is dropped, so the
# app never carries two spellings of the same setting.
run "caller_worker_runtime_replaces_the_default" {
  command = plan

  variables {
    logic_apps = {
      "logic-ldo-uks-tst-01" = {
        app_settings = { functions_worker_runtime = "node" }
      }
    }
  }

  assert {
    condition     = azurerm_logic_app_standard.this["logic-ldo-uks-tst-01"].app_settings == tomap({ functions_worker_runtime = "node" })
    error_message = "A caller's worker runtime, in any case, should replace the module's default."
  }
}

# The opt-out: set_functions_worker_runtime = false leaves the setting out entirely.
run "worker_runtime_can_be_left_out" {
  command = plan

  variables {
    logic_apps = {
      "logic-ldo-uks-tst-01" = {
        set_functions_worker_runtime = false
      }
    }
  }

  assert {
    condition     = length(azurerm_logic_app_standard.this["logic-ldo-uks-tst-01"].app_settings) == 0
    error_message = "With set_functions_worker_runtime = false and no other inputs, the module should add no app settings."
  }
}

# The storage account's identity is its own: an app with identity = { type = "None" } still gets a
# runtime account with a system-assigned identity, which a network security perimeter needs.
run "storage_account_identity_is_not_the_apps" {
  command = plan

  variables {
    logic_apps = {
      "logic-noid-ldo-uks-tst-01" = {
        identity = { type = "None" }
      }
    }
  }

  assert {
    condition     = length(azurerm_logic_app_standard.this["logic-noid-ldo-uks-tst-01"].identity) == 0
    error_message = "type None should still leave the app without an identity."
  }

  assert {
    condition     = azurerm_storage_account.this["logic-noid-ldo-uks-tst-01"].identity[0].type == "SystemAssigned"
    error_message = "The created storage account should get a system-assigned identity whatever the app's identity is."
  }
}

# storage_account_identity = { type = "None" } is the way out of the storage account's
# system-assigned default, and leaves the app's own identity alone.
run "storage_account_identity_none_opts_out" {
  command = plan

  variables {
    logic_apps = {
      "logic-ldo-uks-tst-01" = {
        storage_account_identity = { type = "None" }
      }
    }
  }

  assert {
    condition     = length(azurerm_storage_account.this["logic-ldo-uks-tst-01"].identity) == 0
    error_message = "storage_account_identity type None should leave the created storage account without an identity."
  }

  assert {
    condition     = azurerm_logic_app_standard.this["logic-ldo-uks-tst-01"].identity[0].type == "SystemAssigned"
    error_message = "The opt-out is for the storage account only: the app should keep the system-assigned default."
  }
}

run "storage_account_user_assigned_identity_passes_through" {
  command = plan

  variables {
    logic_apps = {
      "logic-ldo-uks-tst-01" = {
        storage_account_identity = {
          type         = "SystemAssigned, UserAssigned"
          identity_ids = ["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-st-ldo-uks-tst-01"]
        }
      }
    }
  }

  assert {
    condition = (
      azurerm_storage_account.this["logic-ldo-uks-tst-01"].identity[0].type == "SystemAssigned, UserAssigned" &&
      jsonencode(tolist(azurerm_storage_account.this["logic-ldo-uks-tst-01"].identity[0].identity_ids)) == jsonencode(["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-001/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-st-ldo-uks-tst-01"])
    )
    error_message = "A caller's storage account identity should replace the system-assigned default, ids included."
  }

  assert {
    condition     = azurerm_logic_app_standard.this["logic-ldo-uks-tst-01"].identity[0].type == "SystemAssigned"
    error_message = "The storage account's identity should not change the app's."
  }
}

run "rejects_storage_account_user_assigned_identity_without_ids" {
  command = plan

  variables {
    logic_apps = {
      "logic-ldo-uks-tst-01" = {
        storage_account_identity = { type = "UserAssigned" }
      }
    }
  }

  expect_failures = [var.logic_apps]
}

run "rejects_unknown_storage_account_identity_type" {
  command = plan

  variables {
    logic_apps = {
      "logic-ldo-uks-tst-01" = {
        storage_account_identity = { type = "Managed" }
      }
    }
  }

  expect_failures = [var.logic_apps]
}

# Brought storage keeps whatever identity it has, so a storage account identity for it is refused
# rather than ignored.
run "rejects_storage_account_identity_on_brought_storage" {
  command = plan

  variables {
    logic_apps = {
      "logic-byo-ldo-uks-tst-01" = {
        create_storage_account     = false
        storage_account_name       = "stbrought"
        storage_account_access_key = "brought-key"
        storage_account_identity   = { type = "None" }
      }
    }
  }

  expect_failures = [var.logic_apps]
}
