terraform {
  required_version = ">= 1.17.0, < 2.0.0"

  required_providers {
    # Writes each created storage account's connection string to Key Vault through Azure Resource
    # Manager (Microsoft.KeyVault/vaults/secrets), which azurerm can only do on the vault's data
    # plane, so the vault can stay private.
    azapi = {
      source  = "Azure/azapi"
      version = ">= 2.11.0, < 3.0.0"
    }
    azurerm = {
      source  = "hashicorp/azurerm"
      version = ">= 5.0.0, < 6.0.0"
    }
    # Waits for the Key Vault Secrets User grant to land before the app resolves its reference.
    time = {
      source  = "hashicorp/time"
      version = ">= 0.11.0, < 1.0.0"
    }
  }
}
