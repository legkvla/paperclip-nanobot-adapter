-- Read-only schema inspection used while setting up the Nanobot adapter.
-- Run with:
--   PGPASSWORD=paperclip psql -h 127.0.0.1 -p 54329 -U paperclip -d paperclip -f sql/01-inspect-paperclip-schema.sql

\dt
\d+ agents
\d+ instance_settings

select
  table_name,
  column_name,
  data_type
from information_schema.columns
where table_schema = 'public'
  and (
    table_name ilike '%agent%'
    or table_name ilike '%adapter%'
    or table_name ilike '%model%'
    or column_name ilike '%adapter%'
    or column_name ilike '%model%'
    or column_name ilike '%base%'
  )
order by table_name, ordinal_position;
