<!--
  Header for the private example README. Edit this file, then run `just docs`
  (or ./Sort-LdoTerraform.ps1 -IncludeExamples) to regenerate the section between the markers.
  The example's main.tf is embedded into the README automatically (see .terraform-docs.yml).
-->
<div align="center">
  <a href="https://libredevops.org">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://libredevops.org/assets/libre-devops-white.png">
      <img alt="Libre DevOps" src="https://libredevops.org/assets/libre-devops-black.png" width="200">
    </picture>
  </a>
</div>

# Private example

A Logic App Standard whose storage takes no public traffic: blob, file, queue and table private endpoints, the content share created up front, the storage connection string in a private key vault (RBAC, purge protection, public network access off) that the app reads by Key Vault reference through the vault's private endpoint, VNet integration with the content share and all outbound traffic routed through it, and an inbound private endpoint with public access off. WS1 and LRS, no App Service Environment. Not part of the CI self-test, which applies only the minimal and complete examples.

[![Terraform Registry](https://img.shields.io/badge/registry-libre--devops-7B42BC?logo=terraform&logoColor=white)](https://registry.terraform.io/namespaces/libre-devops)
