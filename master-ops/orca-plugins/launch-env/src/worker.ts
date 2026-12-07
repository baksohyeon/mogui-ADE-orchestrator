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
  // One lookup at a time: launches that arrive while it runs share its answer, so a slow host
  // never accumulates in-flight workspace.list calls. The call is aborted and its timer cleared
  // when it settles or after LOOKUP_TIMEOUT_MS.
  let inFlight: Promise<Workspace[]> | undefined

  function listWorkspaces(): Promise<Workspace[]> {
    if (inFlight) return inFlight
    const controller = new AbortController()
    const timer = setTimeout(() => controller.abort(), LOOKUP_TIMEOUT_MS)
    const current: Promise<Workspace[]> = orca.host
      .call('workspace.list', {}, { signal: controller.signal })
      .then((listed) => listed.workspaces)
      .finally(() => {
        clearTimeout(timer)
        if (inFlight === current) inFlight = undefined
      })
    inFlight = current
    return current
  }

  async function logLaunch(agent: string, workspaceId: string | null): Promise<void> {
    let workspace: Workspace | undefined
    if (workspaceId) {
      try {
        workspace = (await listWorkspaces()).find((candidate) => matchesWorkspace(candidate, workspaceId))
      } catch {
        workspace = undefined
      }
    }
    orca.log(
      `agent.launch.before agent=${agent} workspace=${displayWorkspaceId(workspaceId, workspace)} workspace_found=${workspace ? 'yes' : 'no'} env_added=yes`
    )
  }

  // Scope: only launches Orca routes through agent.launch.before. `orca terminal create --command`
  // does not fire this hook; scripts/dispatch prefixes its worker command only when WORKER_ACTOR is set.
  orca.hooks.on('agent.launch.before', (event, next) => {
    // The lookup only feeds the log line, so the launch never waits for it, and a failure
    // while logging must not escape as an unhandled rejection.
    logLaunch(event.agent, event.workspaceId).catch(() => {})

    return next({
      ...event,
      env: {
        ...event.env,
        [ENV_NAME]: ENV_VALUE
      }
    })
  })
}
