import { assert, mockHost, mountWorker, test } from 'orca/testing'
import * as main from './worker'

const launch = (workspaceId: string | null) => ({
  agent: 'codex',
  workspaceId,
  workspaceKind: workspaceId ? ('worktree' as const) : null,
  terminalId: 't1',
  command: 'codex',
  env: { EXISTING: 'kept' }
})

test('adds the environment variable for a local workspace', async () => {
  const host = mockHost({
    results: {
      'workspace.list': {
        workspaces: [
          {
            id: 'identity:wt2:local:ws-local',
            kind: 'worktree',
            name: 'launch-env',
            path: '/tmp/launch-env',
            branch: 'probe',
            hostId: 'local'
          }
        ],
        truncated: false,
        statusTruncated: false
      }
    }
  })
  const worker = await mountWorker(main, { host, hooks: ['agent.launch.before'] })

  assert.deepEqual(await worker.hooks.fire('agent.launch.before', launch('repo-id::/tmp/launch-env')), {
    kind: 'continue',
    event: {
      ...launch('repo-id::/tmp/launch-env'),
      env: { EXISTING: 'kept', XERJ_DISABLE_FEEDBACK: 'true' }
    }
  })
  assert.match(worker.logs[0], /agent=codex workspace=identity:wt2:local:ws-local workspace_found=yes env_added=yes/)
  await worker.deactivate()
})

test('adds the environment variable for remote, WSL, runtime and unknown workspaces', async () => {
  const host = mockHost({
    results: {
      'workspace.list': {
        workspaces: [
          {
            id: 'ws-ssh',
            kind: 'worktree',
            name: 'launch-env-ssh',
            path: '/srv/launch-env',
            branch: 'probe',
            hostId: 'ssh:build'
          },
          {
            id: 'ws-wsl',
            kind: 'worktree',
            name: 'launch-env-wsl',
            path: '\\\\wsl.localhost\\Ubuntu\\workspace\\launch-env',
            branch: 'probe',
            hostId: 'local'
          },
          {
            id: 'ws-runtime',
            kind: 'worktree',
            name: 'launch-env-runtime',
            path: '/runtime/launch-env',
            branch: 'probe',
            hostId: 'runtime:worker'
          }
        ],
        truncated: false,
        statusTruncated: false
      }
    }
  })
  const worker = await mountWorker(main, { host, hooks: ['agent.launch.before'] })

  for (const workspaceId of ['ws-ssh', 'ws-wsl', 'ws-runtime', 'ws-missing', null]) {
    assert.deepEqual(await worker.hooks.fire('agent.launch.before', launch(workspaceId)), {
      kind: 'continue',
      event: {
        ...launch(workspaceId),
        env: { EXISTING: 'kept', XERJ_DISABLE_FEEDBACK: 'true' }
      }
    })
  }
  assert.equal(worker.logs.length, 5)
  assert.ok(worker.logs.slice(0, 3).every((line) => line.includes('workspace_found=yes env_added=yes')))
  assert.ok(worker.logs.slice(3).every((line) => line.includes('workspace_found=no env_added=yes')))
  await worker.deactivate()
})
