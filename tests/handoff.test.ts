import { expect, mock, test } from 'claude-code/testing'

// "Transfer this session" as /account transfer runs it; every hook here stands for the engine.
type Setup = { percentUsed?: number; resetsAt?: string; turns?: number; reason?: 'answer' | 'error'; drop?: boolean; silent?: boolean; status?: object; file?: string }

async function run($: any, on: any, s: Setup) {
  const seen: string[] = []
  const clock = mock.clock(on, { now: Date.parse('2026-01-01T00:00:00Z') })
  on('command.register', () => ({ value: { command: 'account' } }))
  on('session.start', (_: any, e: any) => ({ cwd: e.cwd }))
  on('session.id', () => ({ value: '11111111-2222-4333-8444-555555555555' }))
  on('session.info', () => ({ value: { transcriptPath: '' } }))
  on('session.turns', () => ({ value: s.turns ?? 3 }))
  on('session.usage', () => ({
    value: { startedAt: 0, context: {}, rateLimits: [{ kind: 'five_hour', percentUsed: s.percentUsed ?? 40, resetsAt: s.resetsAt }] },
  }))
  on('process.run', (_: any, e: any) => {
    const line = (e.argv ?? e.command ?? []).join(' ')
    if (line.includes('launch.ps1')) seen.push('launch')
    if (line.includes('carry status')) return { value: { exitCode: 0, stdout: JSON.stringify(s.status ?? { phase: 'export', dir: 'D:\\carry', from: 'a', to: 'b', isTarget: false }), stderr: '' } }
    const stdout = line.endsWith(' json')
      ? JSON.stringify({ active: 'account1', locale: 'en-US', accounts: [{ name: 'account1', label: 'Alex' }, { name: 'account2', label: 'Sam' }] })
      : ''
    return { value: { exitCode: 0, stdout, stderr: '' } }
  })
  const written: string[] = []
  on('fs.write', (_: any, e: any) => { written.push(e.text); return { value: undefined } })
  on('fs.read', (_: any, e: any) => ({ value: String(e.path).endsWith('handoff.md') ? (s.file ?? '') : '{}' }))
  const rows = mock.session(on)
  on('turn.start', (_: any, e: any) => ({ turnId: e.turnId }))
  on('turn.complete', (_: any, e: any) => ({ text: e.answer }))
  on('prompt.submit', (_: any, e: any) => {
    seen.push('note')
    if (s.drop) return { drop: 'refused' }
    if (!s.silent) {
      void (async () => {
        await $.turn.start({ text: 'framed: ' + e.text, turnId: 't1' })
        await $.turn.complete({ turnId: 't1', answer: s.reason === 'error' ? '' : 'the note', reason: s.reason ?? 'answer', isAborted: false, durationMs: 1 })
      })()
    }
    return { text: e.text }
  })
  await $.session.start({ cwd: '/', surface: 'desktop', isInteractive: true })
  const go = () => $.command.run({ command: 'account', args: 'transfer account2' })
  return { seen, clock, go, written, rows }
}

test('the note is written before the switch', async ($, on) => {
  const { seen, clock, go, written } = await run($, on, {})
  await go()
  await clock.advance(5000)
  expect(seen.join(',')).toBe('note,launch')
  expect(written[0]).toBe('the note')
})

test('at the usage limit it switches without a note', async ($, on) => {
  const { seen, clock, go } = await run($, on, { percentUsed: 100, resetsAt: '2026-01-01T02:00:00Z' })
  await go()
  await clock.advance(5000)
  expect(seen.join(',')).toBe('launch')
})

test('a limit that has been reset since does not count', async ($, on) => {
  const { seen, clock, go } = await run($, on, { percentUsed: 100, resetsAt: '2025-12-31T23:00:00Z' })
  await go()
  await clock.advance(5000)
  expect(seen.join(',')).toBe('note,launch')
})

test('an empty session needs no note', async ($, on) => {
  const { seen, clock, go } = await run($, on, { turns: 0 })
  await go()
  await clock.advance(5000)
  expect(seen.join(',')).toBe('launch')
})

test('a failed or refused note never stops the switch', async ($, on) => {
  const { seen, clock, go } = await run($, on, { reason: 'error' })
  await go()
  await clock.advance(5000)
  expect(seen.join(',')).toBe('note,launch')
})

test('a dropped prompt never stops the switch', async ($, on) => {
  const { seen, clock, go } = await run($, on, { drop: true })
  await go()
  await clock.advance(5000)
  expect(seen.join(',')).toBe('note,launch')
})

test('no answer: switches after four minutes, once', async ($, on) => {
  const { seen, clock, go } = await run($, on, { silent: true })
  await go()
  await clock.advance(60000)
  expect(seen.join(',')).toBe('note')
  await clock.advance(200000)
  expect(seen.join(',')).toBe('note,launch')
})

test('transfer again: switches at once', async ($, on) => {
  const { seen, clock, go } = await run($, on, { silent: true })
  await go()
  await clock.advance(1000)
  await go()
  await clock.advance(1000)
  expect(seen.join(',')).toBe('note,launch')
})

const MOVED = { phase: 'exported', dir: 'D:\\\\carry', from: 'a', to: 'b', isTarget: true }

test('in the new account Claude is told to read the note', async ($, on) => {
  const { clock, rows } = await run($, on, { status: MOVED, file: 'the note' })
  await clock.advance(100)
  expect(JSON.stringify(rows.appended())).toMatch(/thinking you wrote.*read the handoff note.*handoff\.md/)
})

test('without a note Claude is told to go back over the conversation', async ($, on) => {
  const { clock, rows } = await run($, on, { status: MOVED })
  await clock.advance(100)
  expect(JSON.stringify(rows.appended())).toMatch(/No handoff note could be written/)
})
