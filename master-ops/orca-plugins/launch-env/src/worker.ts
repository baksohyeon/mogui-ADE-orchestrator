import type { OrcaWorkerApi } from 'orca/worker'

const ENV_NAME = 'XERJ_DISABLE_FEEDBACK'
const ENV_VALUE = 'true'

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
        const { workspaces } = await orca.host.call('workspace.list')
        workspace = workspaces.find((candidate) => matchesWorkspace(candidate, event.workspaceId!))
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
