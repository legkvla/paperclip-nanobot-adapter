# REST registration notes

Paperclip can register this adapter through the REST API.

Relevant source checkout:

- `/Users/vl/dev/agents/paperclip/server/src/app.ts`
  mounts `adapterRoutes()` under `/api`.
- `/Users/vl/dev/agents/paperclip/server/src/routes/adapters.ts`
  defines `POST /api/adapters/install`.
- `/Users/vl/dev/agents/paperclip/server/src/routes/agents.ts`
  defines `POST /api/companies/:companyId/agents` and `PATCH /api/agents/:id`.
- `/Users/vl/dev/agents/paperclip/packages/shared/src/validators/agent.ts`
  allows non-builtin adapter type strings through `agentAdapterTypeSchema`.

The bootstrap script uses:

```sh
POST /api/adapters/install
{
  "packageName": "/Users/vl/.paperclip/instances/default/adapter-plugins/paperclip-nanobot-adapter",
  "isLocalPath": true
}
```

Then it creates or updates an agent with:

```sh
POST /api/companies/:companyId/agents
PATCH /api/agents/:agentId?companyId=:companyId
```

In `local_trusted` mode the local board actor can call these endpoints without an API key. If Paperclip is running in authenticated mode, set `PAPERCLIP_API_KEY` before running the bootstrap script.
