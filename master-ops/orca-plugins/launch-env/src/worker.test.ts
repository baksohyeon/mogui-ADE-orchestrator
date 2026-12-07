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

const waitForLogs = async (worker: { logs: string[] }, count: number) => {
  for (let i = 0; i < 100 && worker.logs.length < count; i++) await new Promise((r) => setTimeout(r, 10))
  if (worker.logs.length < count) {
    throw new Error(`Timed out waiting for ${count} launch log(s); got ${worker.logs.length}`)
  }
}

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
  await waitForLogs(worker, 1)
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
  await waitForLogs(worker, 5)
  assert.equal(worker.logs.length, 5)
  assert.ok(worker.logs.slice(0, 3).every((line) => line.includes('workspace_found=yes env_added=yes')))
  assert.ok(worker.logs.slice(3).every((line) => line.includes('workspace_found=no env_added=yes')))
  await worker.deactivate()
})

// A host whose workspace.list never answers on its own: it settles only when the call's signal aborts.
function hangingOrca() {
  const signals: AbortSignal[] = []
  const logs: string[] = []
  let handler: ((event: ReturnType<typeof launch>, next: (e: unknown) => unknown) => unknown) | undefined
  const orca = {
    log: (line: string) => logs.push(line),
    hooks: { on: (_name: string, fn: typeof handler) => (handler = fn) },
    host: {
      call: (_method: string, _params: unknown, options: { signal: AbortSignal }) => {
        signals.push(options.signal)
        return new Promise((_resolve, reject) => {
          options.signal.addEventListener('abort', () => reject(new Error('cancelled')))
        })
      }
    }
  }
  return { orca, signals, logs, fire: (id: string) => handler!(launch(id), (e) => e) }
}

test('continues the launch without waiting for a slow workspace lookup', async () => {
  const fake = hangingOrca()
  main.default(fake.orca as never)

  const result = fake.fire('ws-slow') as { env: Record<string, string> }

  assert.equal(result.env.XERJ_DISABLE_FEEDBACK, 'true')
  assert.equal(fake.logs.length, 0)
  await waitForLogs(fake, 1)
  assert.match(fake.logs[0], /workspace_found=no env_added=yes/)
})

test('shares one lookup between overlapping launches and aborts it at the timeout', async () => {
  const fake = hangingOrca()
  main.default(fake.orca as never)

  fake.fire('ws-a')
  fake.fire('ws-b')
  fake.fire('ws-c')

  assert.equal(fake.signals.length, 1)
  assert.equal(fake.signals[0].aborted, false)
  await waitForLogs(fake, 3)
  assert.equal(fake.signals[0].aborted, true)
  assert.equal(fake.logs.length, 3)
  // The slot is free again after the lookup settles, so the next launch starts a new one.
  fake.fire('ws-d')
  assert.equal(fake.signals.length, 2)
  await waitForLogs(fake, 4)
})

test('clears the lookup timer when the host answers in time', async () => {
  const realClear = globalThis.clearTimeout
  const realSet = globalThis.setTimeout
  const lookupTimers: unknown[] = []
  const cleared: unknown[] = []
  globalThis.setTimeout = ((fn: () => void, ms?: number, ...rest: unknown[]) => {
    const id = (realSet as (...a: unknown[]) => unknown)(fn, ms, ...rest)
    if (ms === 500) lookupTimers.push(id)
    return id
  }) as typeof setTimeout
  globalThis.clearTimeout = ((t: never) => (cleared.push(t), realClear(t))) as typeof clearTimeout
  try {
    const host = mockHost({
      results: { 'workspace.list': { workspaces: [], truncated: false, statusTruncated: false } }
    })
    const worker = await mountWorker(main, { host, hooks: ['agent.launch.before'] })
    await worker.hooks.fire('agent.launch.before', launch('ws-fast'))
    await waitForLogs(worker, 1)
    assert.equal(lookupTimers.length, 1)
    assert.ok(cleared.includes(lookupTimers[0]))
    await worker.deactivate()
  } finally {
    globalThis.clearTimeout = realClear
    globalThis.setTimeout = realSet
  }
})

test('does not leak an unhandled rejection when the log call throws', async () => {
  const fake = hangingOrca()
  fake.orca.log = () => {
    throw new Error('log failed')
  }
  const unhandled: unknown[] = []
  const onUnhandled = (reason: unknown) => unhandled.push(reason)
  process.on('unhandledRejection', onUnhandled)
  try {
    main.default(fake.orca as never)
    const result = fake.fire('ws-log-throws') as { env: Record<string, string> }
    assert.equal(result.env.XERJ_DISABLE_FEEDBACK, 'true')
    await new Promise((r) => setTimeout(r, 700))
    assert.deepEqual(unhandled, [])
  } finally {
    process.off('unhandledRejection', onUnhandled)
  }
})
