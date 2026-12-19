provider "azurerm" {
  features {
    resource_group {
      # Application Insights auto-creates an untracked "Smart Detection" action group in the
      # group; without this, the disposable stack's destroy is blocked by it.
      prevent_deletion_if_contains_resources = false
    }
  }

  # azurerm 5 registers no resource providers by default, so name the ones this example needs: the
  # plan and logic app, the storage account, and the Application Insights component with its Log
  # Analytics workspace.
  resource_providers_to_register = [
    "Microsoft.Insights",
    "Microsoft.OperationalInsights",
    "Microsoft.Storage",
    "Microsoft.Web",
  ]

  storage_use_azuread = true
  use_oidc            = true
}

# The module writes the storage connection string to Key Vault through azapi. With the
# storage_connection_string_in_key_vault opt-out it creates nothing with it, but the provider is
# still configured, so it signs in the same way as azurerm.
provider "azapi" {
  use_oidc = true
}
