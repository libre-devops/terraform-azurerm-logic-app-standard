policytest {
  targets = ["logic_app_standard.policy.hcl"]
}

# What the module builds when only the required inputs are given: the connection string is in the
# vault named by storage_key_vault_id, and no account name is set.
resource "azurerm_logic_app_standard" "module_defaults" {
  attrs = {
    https_only                               = true
    ftp_publish_basic_authentication_enabled = false
    scm_publish_basic_authentication_enabled = false
    storage_account_name                     = null
  }
}

# The same app on a later plan: the provider reads the missing account name back as an empty string.
resource "azurerm_logic_app_standard" "module_defaults_after_the_first_apply" {
  attrs = {
    https_only                               = true
    ftp_publish_basic_authentication_enabled = false
    scm_publish_basic_authentication_enabled = false
    storage_account_name                     = ""
  }
}

resource "azurerm_logic_app_standard" "http_allowed" {
  expect_failure = true
  attrs = {
    https_only                               = false
    ftp_publish_basic_authentication_enabled = false
    scm_publish_basic_authentication_enabled = false
    storage_account_name                     = null
  }
}

resource "azurerm_logic_app_standard" "ftp_password_allowed" {
  expect_failure = true
  attrs = {
    https_only                               = true
    ftp_publish_basic_authentication_enabled = true
    scm_publish_basic_authentication_enabled = false
    storage_account_name                     = null
  }
}

resource "azurerm_logic_app_standard" "scm_password_allowed" {
  expect_failure = true
  attrs = {
    https_only                               = true
    ftp_publish_basic_authentication_enabled = false
    scm_publish_basic_authentication_enabled = true
    storage_account_name                     = null
  }
}

resource "azurerm_logic_app_standard" "storage_key_in_app_settings" {
  expect_failure = true
  attrs = {
    https_only                               = true
    ftp_publish_basic_authentication_enabled = false
    scm_publish_basic_authentication_enabled = false
    storage_account_name                     = "stexample001"
  }
}
