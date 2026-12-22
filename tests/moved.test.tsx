import { expect, mock, test } from 'claude-code/testing'

// "Transfer this session" and the first message in the new account; each hook stands for the engine.
const MOVED = { phase: 'done', dir: 'D:\\carry', from: 'a', to: 'b', isTarget: true, catchup: true, due: true }

async function setup($: any, on: any, s: { status: any; recent?: string; historyFails?: boolean; drop?: boolean; slow?: boolean }) {
  const clock = mock.clock(on, { now: 1_800_000_000_000 })
  const session = mock.session(on)
  const calls: string[] = []
  const prompts: any[] = []
  const titles: string[] = ['Lamp']
  on('classic.UserPromptSubmit', () => ({}))
  let release = () => {}
  const held = new Promise<void>(r => (release = r))
  on('command.register', () => ({ value: { command: 'account' } }))
  on('session.start', (_: any, e: any) => ({ cwd: e.cwd }))
  on('session.id', () => ({ value: '11111111-2222-4333-8444-555555555555' }))
  on('session.info', () => ({ value: { transcriptPath: 'D:\\t.jsonl' } }))
  on('fs.read', (_: any, e: any) => ({ value: String(e.path).endsWith('recent.md') ? (s.recent ?? '') : '{}' }))
  on('fs.write', () => ({ value: undefined }))
  on('process.run', async (_: any, e: any) => {
    const line: string = e.argv.join(' ')
    const m = /(carry \w+|launch\.ps1 \w+)/.exec(line)?.[1]
    if (m) calls.push(line.includes('caught-up') ? 'caught-up' : m)
    let stdout = ''
    if (line.includes('title-hook.ps1')) {
      const t = titles.shift()
      if (t) stdout = JSON.stringify({ hookSpecificOutput: { hookEventName: 'SessionStart', sessionTitle: t } })
    }
    if (m === 'carry status') stdout = JSON.stringify(s.status)
    if (m === 'carry history') {
      if (s.slow) await held
      if (s.historyFails) return { value: { exitCode: 1, stdout: '', stderr: 'no' } }
      stdout = 'D:\\carry\\history.md'
    }
    if (line.endsWith(' json')) stdout = JSON.stringify({ active: 'account1', locale: 'en-US', accounts: [{ name: 'account1', label: 'Alex' }, { name: 'account2', label: 'Sam' }] })
    return { value: { exitCode: 0, stdout, stderr: '' } }
  })
  on('prompt.submit', (_: any, e: any) => {
    prompts.push(e)
    return s.drop ? { drop: 'no' } : { text: e.text, context: e.context }
  })
  on('ui.render', ($$: any, e: any) => {
    const { Text } = $$.ui.resolve(e)
    return <Text>engine</Text>
  })
  await $.session.start({ cwd: '/', surface: 'desktop', isInteractive: true })
  await clock.advance(100)
  const say = (text: string) => $.prompt.submit({ text, wait: false, origin: { kind: 'user' } })
  return { clock, session, calls, prompts, say, release, titles }
}

test('the first message brings the earlier conversation along, once', async ($, on) => {
  const { prompts, calls, say } = await setup($, on, { status: MOVED, recent: '[thinking] the lamp was tricky' })
  await say('go on')
  await say('and now?')
  expect(prompts[0].text).toBe('go on')
  expect(prompts[0].context.length).toBe(1)
  expect(prompts[0].context[0]).toMatch(/the lamp was tricky/)
  expect(prompts[0].context[0]).toMatch(/history\.md/)
  expect(prompts[1].context ?? 'none').toBe('none')
  expect(calls.filter(c => c === 'caught-up').length).toBe(1)
})

test('sent before it is ready: the message waits and still brings it', async ($, on) => {
  const { prompts, say, release } = await setup($, on, { status: MOVED, recent: 'RECENT', slow: true })
  const sent = say('quick')
  await Promise.resolve()
  expect(prompts.length).toBe(0)
  release()
  await sent
  expect(prompts[0].context[0]).toMatch(/RECENT/)
})

test('switched from another chat, nothing on record but the other account: still catches up', async ($, on) => {
  const { prompts, calls, say } = await setup($, on, { status: { due: true }, recent: 'RECENT' })
  await say('hi')
  expect(prompts[0].context[0]).toMatch(/RECENT/)
  expect(calls.includes('carry seen')).toBe(true)
})

test('the title comes with every message until it is changed', async ($, on) => {
  const { say, titles } = await setup($, on, { status: {} })
  const submit = () => $.classic.UserPromptSubmit({ prompt: 'x' } as any).then((r: any) => r.sessionTitle)
  void say
  titles.push('Lamp', 'Lamp')
  expect([await submit(), await submit()].join()).toBe('Lamp,Lamp')
  expect(String(await submit().then(() => submit()))).toBe('undefined')
})

test('a dropped message does not use it up', async ($, on) => {
  const { calls, say } = await setup($, on, { status: MOVED, recent: 'RECENT', drop: true })
  await say('x')
  expect(calls.includes('caught-up')).toBe(false)
})

test('without the file the message still goes through, with a hint', async ($, on) => {
  const { prompts, say } = await setup($, on, { status: MOVED, historyFails: true })
  await say('go on')
  expect(prompts[0].context[0]).toMatch(/go back over the conversation/)
})

test('any other session: message untouched, nothing prepared', async ($, on) => {
  const { prompts, calls, say } = await setup($, on, { status: { ...MOVED, catchup: false, due: false } })
  await say('hello')
  expect(prompts[0].context ?? 'none').toBe('none')
  expect(calls.includes('carry history')).toBe(false)
  await say('again')
  expect(calls.filter(c => c === 'carry seen').length).toBe(1)
})

test('the bar tells when it is ready and goes with the first message', async ($, on) => {
  const { say } = await setup($, on, { status: MOVED, recent: 'RECENT' })
  const ui = await $.ui.mount({ plugin: 'hotswitch', component: 'AbovePrompt', surface: 'desktop', props: { hasSurvey: false } } as any)
  expect((await ui.find({ type: 'Text', text: /Ready/ }))?.text ?? '').toMatch(/next message/)
  await say('go on')
  expect((await ui.find({ type: 'Text', text: /Ready/ }))?.text ?? 'gone').toBe('gone')
  await ui.unmount()
})

test('transfer shows the bar and starts the switch once', async ($, on) => {
  const { calls } = await setup($, on, { status: { ...MOVED, isTarget: false, phase: 'export' } })
  await $.command.run({ command: 'account', args: 'transfer account2' } as any)
  const ui = await $.ui.mount({ plugin: 'hotswitch', component: 'AbovePrompt', surface: 'desktop', props: { hasSurvey: false } } as any)
  expect((await ui.find({ type: 'Text', text: /restarting/ }))?.text ?? '').toMatch(/restarting/)
  const boxes = await ui.findAll({ type: 'Box' })
  expect(boxes.some((b: any) => b.props.width === '95%' && b.props.backgroundColor === 'claude')).toBe(true)
  expect(calls.filter(c => c.startsWith('launch')).length).toBe(1)
  await ui.unmount()
})

test('the decisions note is added last, the other sections stay', async ($, on) => {
  on('prompt.compose', () => ({ sections: [{ id: 'intro', text: 'hello', scope: 'shared' }] }))
  const facts = { model: 'm', promptModel: 'm', surfaces: [], tools: [], outputStyle: null, traits: [] }
  const first = await $.prompt.compose(facts)
  expect(first.sections.map((x: any) => x.id).join(',')).toBe('intro,hotswitch:decisions')
  expect(JSON.stringify(await $.prompt.compose(facts))).toBe(JSON.stringify(first))
})
