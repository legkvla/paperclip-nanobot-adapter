-- Read-only verification for the Nanobot adapter and agent.
-- External adapter registration is stored in ~/.paperclip/adapter-plugins.json,
-- not in the Paperclip Postgres database. This verifies only the agent record.

select
  id,
  company_id,
  name,
  status,
  adapter_type,
  adapter_config ->> 'url' as nanobot_url,
  adapter_config ->> 'model' as nanobot_model,
  adapter_config ->> 'postIssueComment' as post_issue_comment,
  runtime_config,
  last_heartbeat_at
from agents
where adapter_type = 'nanobot_chat'
   or name ilike 'nanobot'
order by created_at;
