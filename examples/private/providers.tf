provider "azurerm" {
  features {}

  # azurerm 5 registers no resource providers by default, so name the ones this example needs: the
  # network, endpoints and DNS zones, the storage account, and the plan and logic app.
  resource_providers_to_register = [
    "Microsoft.Network",
    "Microsoft.Storage",
    "Microsoft.Web",
  ]

  storage_use_azuread = true
  use_oidc            = true
}
