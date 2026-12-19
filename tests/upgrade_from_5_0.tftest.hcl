# A typical 5.0.x call, planned with this release. Pins what an existing caller must not see move:
# the resource addresses and keys, the derived names (for keys whose storage name fits 24
# characters), the storage credentials fed to the app, and the app settings. The in-place changes
# listed in the upgrade notes (the app's and the storage account's system-assigned identities, the
# worker runtime setting, and the runtime account's hardening) are asserted too. From 5.2.0 a call
# with created storage needs storage_key_vault_id or the storage_connection_string_in_key_vault =
# false opt-out (the plan fails otherwise, see the defaults tests); with the opt-out it plans as
# 5.1.x did.
#   terraform init -backend=false && terraform test

mock_provider "azurerm" {
  mock_resource "azurerm_storage_account" {
    defaults = {
      id                 = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-prd-001/providers/Microsoft.Storage/storageAccounts/stmock"
      primary_access_key = "bW9ja2tleQ=="
    }
  }

  mock_resource "azurerm_service_plan" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-prd-001/providers/Microsoft.Web/serverFarms/asp-mock"
    }
  }
}

mock_provider "azapi" {}

mock_provider "time" {}

variables {
  resource_group_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-prd-001"
  location          = "uksouth"
  tags              = { Environment = "prd" }

  service_plans = {
    "asp-shared-ldo-uks-prd-001" = { sku_name = "WS2" }
  }

  logic_apps = {
    # Nothing but a name: auto WS1 plan, created storage.
    "logic-ldo-uks-prd-001" = { storage_connection_string_in_key_vault = false }

    # A shared plan, an identity, app settings and site_config.
    "logic-api-ldo-uks-prd-002" = {
      service_plan_key = "asp-shared-ldo-uks-prd-001"
      identity         = { type = "SystemAssigned" }
      app_settings     = { WORKFLOWS_SUBSCRIPTION_ID = "00000000-0000-0000-0000-000000000000" }
      site_config      = { always_on = true }

      storage_connection_string_in_key_vault = false
    }

    # Bring-your-own storage.
    "logic-byo-ldo-uks-prd-003" = {
      create_storage_account     = false
      storage_account_name       = "stbroughtldouksprd003"
      storage_account_access_key = "brought-key"
    }
  }
}

run "addresses_and_names_do_not_move" {
  command = plan

  assert {
    condition = (
      jsonencode(sort(keys(azurerm_logic_app_standard.this))) == jsonencode(["logic-api-ldo-uks-prd-002", "logic-byo-ldo-uks-prd-003", "logic-ldo-uks-prd-001"]) &&
      jsonencode(sort(keys(azurerm_service_plan.this))) == jsonencode(["asp-shared-ldo-uks-prd-001"]) &&
      jsonencode(sort(keys(azurerm_service_plan.auto))) == jsonencode(["logic-byo-ldo-uks-prd-003", "logic-ldo-uks-prd-001"]) &&
      jsonencode(sort(keys(azurerm_storage_account.this))) == jsonencode(["logic-api-ldo-uks-prd-002", "logic-ldo-uks-prd-001"])
    )
    error_message = "The 5.0.x resource addresses and keys should be unchanged."
  }

  assert {
    condition = (
      azurerm_service_plan.auto["logic-ldo-uks-prd-001"].name == "asp-logic-ldo-uks-prd-001" &&
      azurerm_service_plan.auto["logic-ldo-uks-prd-001"].sku_name == "WS1"
    )
    error_message = "Auto plans should keep the asp-<app> name and the WS1 SKU."
  }

  # 5.0.x derived the name as substr("st" + flattened key, 0, 24); every name that fits must come
  # out the same.
  assert {
    condition = alltrue([
      for k, s in azurerm_storage_account.this :
      s.name == substr("st${replace(replace(lower(k), "-", ""), "_", "")}", 0, 24)
    ])
    error_message = "Storage account names that fit 24 characters should be what 5.0.x derived."
  }

  assert {
    condition = (
      azurerm_storage_account.this["logic-ldo-uks-prd-001"].name == "stlogicldouksprd001" &&
      azurerm_storage_account.this["logic-api-ldo-uks-prd-002"].name == "stlogicapildouksprd002"
    )
    error_message = "The pinned 5.0.x storage account names should not change."
  }

  assert {
    condition = (
      azurerm_logic_app_standard.this["logic-byo-ldo-uks-prd-003"].storage_account_name == "stbroughtldouksprd003" &&
      azurerm_logic_app_standard.this["logic-byo-ldo-uks-prd-003"].storage_key_vault_secret_id == null
    )
    error_message = "Brought storage should still be fed by name and key."
  }

  # No new resources, settings or routing for a call that uses none of the 5.1.0 inputs.
  assert {
    condition = (
      length(azurerm_storage_share.this) == 0 &&
      length(azurerm_role_assignment.app_insights) == 0 &&
      length(local.private_storage_apps) == 0 &&
      alltrue([for k, n in local.share_names : n == null])
    )
    error_message = "A 5.0.x call should get no share, no role assignment and no content share name."
  }

  # The listed in-place change from 5.1.2: every app also gets FUNCTIONS_WORKER_RUNTIME = dotnet,
  # which Learn lists as required for Standard. Otherwise the settings are exactly the caller's.
  assert {
    condition = (
      jsonencode(azurerm_logic_app_standard.this["logic-ldo-uks-prd-001"].app_settings) == jsonencode({ FUNCTIONS_WORKER_RUNTIME = "dotnet" }) &&
      jsonencode(azurerm_logic_app_standard.this["logic-api-ldo-uks-prd-002"].app_settings) == jsonencode({ FUNCTIONS_WORKER_RUNTIME = "dotnet", WORKFLOWS_SUBSCRIPTION_ID = "00000000-0000-0000-0000-000000000000" })
    )
    error_message = "App settings should be the caller's plus FUNCTIONS_WORKER_RUNTIME = dotnet."
  }

  assert {
    condition     = alltrue([for k, a in azurerm_logic_app_standard.this : a.vnet_content_share_enabled == null])
    error_message = "Content share routing should be left alone."
  }

  # The listed in-place change: apps that set no identity now get a system-assigned one.
  assert {
    condition     = alltrue([for k, a in azurerm_logic_app_standard.this : a.identity[0].type == "SystemAssigned"])
    error_message = "Apps without an identity should get the system-assigned default; the explicit one is unchanged."
  }

  # The listed in-place change from 5.2.0: every module-created runtime storage account gets a
  # system-assigned identity of its own, which a network security perimeter needs.
  assert {
    condition     = alltrue([for k, s in azurerm_storage_account.this : length(s.identity) == 1 && s.identity[0].type == "SystemAssigned"])
    error_message = "Created storage accounts should get a system-assigned identity."
  }

  # The listed in-place change from 5.2.0: the runtime account's hardening that keeps keys on.
  assert {
    condition = alltrue([
      for k, s in azurerm_storage_account.this :
      s.shared_access_key_enabled == true && s.default_to_oauth_authentication == true && s.local_user_enabled == false && s.allowed_copy_scope == "AAD"
    ])
    error_message = "Created storage accounts should keep shared keys on and get the 5.2.0 hardening."
  }
}
