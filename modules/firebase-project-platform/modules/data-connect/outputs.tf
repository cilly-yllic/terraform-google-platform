output "services" {
  description = "Map of Data Connect services, keyed by service_id."
  value = {
    for sid, mod in google_firebase_data_connect_service.this : sid => {
      resource_name = mod.name
      location      = mod.location
    }
  }
}

output "cloud_sql_instances" {
  description = "Map of Cloud SQL instances (deduplicated), keyed by instance_id."
  # tomap: maintenance_window が null の instance と値のある instance が混ざっても、map の型に揃える
  value = tomap({
    for iid, mod in google_sql_database_instance.this : iid => {
      name             = mod.name
      connection_name  = mod.connection_name
      region           = mod.region
      database_version = mod.database_version
      # { day, hour, update_track } (UTC)。省略時は null
      maintenance_window = length(mod.settings[0].maintenance_window) == 0 ? null : {
        day          = tonumber(mod.settings[0].maintenance_window[0].day)
        hour         = tonumber(mod.settings[0].maintenance_window[0].hour)
        update_track = tostring(mod.settings[0].maintenance_window[0].update_track)
      }
      point_in_time_recovery = coalesce(mod.settings[0].backup_configuration[0].point_in_time_recovery_enabled, false)
    }
  })
}

output "cloud_sql_databases" {
  description = "Map of Cloud SQL databases, keyed by '{instance_id}/{database}'."
  value = {
    for key, mod in google_sql_database.this : key => {
      instance = mod.instance
      name     = mod.name
    }
  }
}

output "cloud_sql_users" {
  description = "Map of Cloud SQL users, keyed by '{instance_id}/{name}'. Passwords are never exported."
  value = {
    for key, u in google_sql_user.this : key => {
      instance = u.instance
      name     = u.name
      type     = u.type
    }
  }
}
