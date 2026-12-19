provider "azurerm" {
  features {}

  # azurerm 5 registers no resource providers by default, so name the ones this example needs: the
  # network, endpoints and DNS zones, the key vault and the identity that reads it, the storage
  # account, and the plan and logic app.
  resource_providers_to_register = [
    "Microsoft.KeyVault",
    "Microsoft.ManagedIdentity",
    "Microsoft.Network",
    "Microsoft.Storage",
    "Microsoft.Web",
  ]

  storage_use_azuread = true
  use_oidc            = true
}

# The module writes the storage connection string to the vault through Azure Resource Manager.
provider "azapi" {
  use_oidc = true
}
