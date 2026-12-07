import type { OrcaWorkerApi } from 'orca/worker'

const ENV_NAME = 'XERJ_DISABLE_FEEDBACK'
const ENV_VALUE = 'true'
const LOOKUP_TIMEOUT_MS = 500

type Workspace = {
  id: string
  path: string
  hostId: string | null
}

function normalizePath(path: string): string {
  return path.replaceAll('\\', '/').replace(/\/$/, '')
}

function matchesWorkspace(workspace: Workspace, workspaceId: string): boolean {
  if (workspace.id === workspaceId) return true
  const separator = workspaceId.indexOf('::')
  return separator > 0 && normalizePath(workspaceId.slice(separator + 2)) === normalizePath(workspace.path)
}

function displayWorkspaceId(workspaceId: string | null, workspace?: Workspace): string {
  if (workspace) return workspace.id
  if (!workspaceId) return 'null'
  const separator = workspaceId.indexOf('::')
  return separator > 0 ? `${workspaceId.slice(0, separator)}::<path>` : workspaceId
}

export default function activate(orca: OrcaWorkerApi): void {
  orca.hooks.on('agent.launch.before', async (event, next) => {
    let workspace: Workspace | undefined

    if (event.workspaceId) {
      try {
        // The lookup only feeds the log line, so a slow host must not hold the launch: give up
        // after LOOKUP_TIMEOUT_MS and continue with workspace_found=no.
        const lookup = orca.host.call('workspace.list')
        const timeout = new Promise<null>((resolve) => setTimeout(() => resolve(null), LOOKUP_TIMEOUT_MS))
        const listed = await Promise.race([lookup, timeout])
        workspace = listed?.workspaces.find((candidate) => matchesWorkspace(candidate, event.workspaceId!))
      } catch {
        workspace = undefined
      }
    }

    orca.log(
      `agent.launch.before agent=${event.agent} workspace=${displayWorkspaceId(event.workspaceId, workspace)} workspace_found=${workspace ? 'yes' : 'no'} env_added=yes`
    )

    return next({
      ...event,
      env: {
        ...event.env,
        [ENV_NAME]: ENV_VALUE
      }
    })
  })
}
