provider "azurerm" {
  features {}

  # azurerm 5 registers no resource providers by default, so name the ones this example needs: the
  # plan and logic app, and the storage account.
  resource_providers_to_register = [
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
