# Checks warn; they never block. Anything that would build a broken app is a variable validation
# instead, so it fails the plan.

# A brought service_plan_id cannot be inspected at plan time. On an App Service Environment v3 the
# app is already in the network, so no integration subnet is needed; anywhere else a
# private-storage app without one cannot reach its storage and will not start.
check "private_storage_has_a_network_path" {
  assert {
    condition = alltrue([
      for a in values(var.logic_apps) :
      !a.private_storage || a.virtual_network_subnet_id != null || a.service_plan_id == null
    ])
    error_message = "A private_storage app on a brought service_plan_id has no virtual_network_subnet_id. That is right on an App Service Environment v3 plan; on any other plan the app cannot reach its storage."
  }
}
