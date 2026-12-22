import { expect, mock, test } from 'claude-code/testing'

// A moved session opens in the new account; every hook here stands for the engine.
async function open($: any, on: any, status: object, historyWorks: boolean) {
  const clock = mock.clock(on)
  const session = mock.session(on)
  on('command.register', () => ({ value: { command: 'account' } }))
  on('session.start', (_: any, e: any) => ({ cwd: e.cwd }))
  on('session.id', () => ({ value: '11111111-2222-4333-8444-555555555555' }))
  on('session.info', () => ({ value: { transcriptPath: 'D:\\t.jsonl' } }))
  on('fs.read', () => ({ value: '{}' }))
  on('fs.write', () => ({ value: undefined }))
  on('process.run', (_: any, e: any) => {
    const line = e.argv.join(' ')
    if (line.includes('carry status')) return { value: { exitCode: 0, stdout: JSON.stringify(status), stderr: '' } }
    if (line.includes('carry history')) return { value: { exitCode: historyWorks ? 0 : 1, stdout: historyWorks ? 'D:\\carry\\history.md' : '', stderr: '' } }
    return { value: { exitCode: 0, stdout: '', stderr: '' } }
  })
  await $.session.start({ cwd: '/', surface: 'desktop', isInteractive: true })
  await clock.advance(100)
  return JSON.stringify(session.appended())
}
const MOVED = { phase: 'exported', dir: 'D:\\carry', from: 'a', to: 'b', isTarget: true }

test('Claude is told to catch up from the file with its thinking', async ($, on) => {
  expect(await open($, on, MOVED, true)).toMatch(/same conversation.*earlier thinking.*history\.md/)
})

test('without the file Claude is still told to catch up', async ($, on) => {
  expect(await open($, on, MOVED, false)).toMatch(/go back over the conversation once/)
})

test('any other session gets no note', async ($, on) => {
  expect(await open($, on, { ...MOVED, phase: 'done' }, true)).toBe('[]')
})

test('the decisions note is added last, the other sections stay', async ($, on) => {
  on('prompt.compose', () => ({ sections: [{ id: 'intro', text: 'hello', scope: 'shared' }] }))
  const facts = { model: 'm', promptModel: 'm', surfaces: [], tools: [], outputStyle: null, traits: [] }
  const first = await $.prompt.compose(facts)
  expect(first.sections.map((x: any) => x.id).join(',')).toBe('intro,hotswitch:decisions')
  expect(JSON.stringify(await $.prompt.compose(facts))).toBe(JSON.stringify(first))
})
