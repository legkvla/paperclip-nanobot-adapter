-- Read-only query used to inspect the existing Paperclip agent adapter config.
-- This setup was applied through REST, not direct SQL mutation.

select
  id,
  company_id,
  name,
  role,
  title,
  status,
  adapter_type,
  adapter_config,
  runtime_config,
  metadata
from agents
order by created_at;

select *
from instance_settings;
