# The secure defaults of this module's Standard logic apps. In an HCP Terraform or Terraform Enterprise
# policy set they check every azurerm_logic_app_standard in a plan, whichever module or resource block
# it comes from.
policy {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = ">= 5.0.0, < 6.0.0"
    }
  }
}

resource_policy "azurerm_logic_app_standard" "https_only" {
  enforcement_level = "advisory"

  enforce {
    condition     = attrs.https_only == true
    error_message = "Set https_only to true, so that plain HTTP requests are redirected to HTTPS."
  }
}

resource_policy "azurerm_logic_app_standard" "ftp_basic_auth_off" {
  enforcement_level = "advisory"

  enforce {
    condition     = attrs.ftp_publish_basic_authentication_enabled == false
    error_message = "Set ftp_publish_basic_authentication_enabled to false, so that nobody can sign in over FTP with the publishing user name and password."
  }
}

resource_policy "azurerm_logic_app_standard" "scm_basic_auth_off" {
  enforcement_level = "advisory"

  enforce {
    condition     = attrs.scm_publish_basic_authentication_enabled == false
    error_message = "Set scm_publish_basic_authentication_enabled to false, so that a deployment signs in with Microsoft Entra ID and not with the publishing password."
  }
}

resource_policy "azurerm_logic_app_standard" "storage_key_in_key_vault" {
  enforcement_level = "advisory"

  enforce {
    # The provider takes either storage_account_name with its key, or storage_key_vault_secret_id. The
    # name is read because the plan knows it, and may not know the id of a secret it still has to write.
    # Once the app exists, the provider reads a name that is not set back as an empty string.
    condition     = attrs.storage_account_name == null || attrs.storage_account_name == ""
    error_message = "Set storage_key_vault_secret_id in place of storage_account_name and storage_account_access_key (storage_connection_string_in_key_vault = true in the Libre DevOps module), so that the app settings hold a Key Vault reference and not the account key. Ignore this if the app has no private way to reach a vault."
  }
}
