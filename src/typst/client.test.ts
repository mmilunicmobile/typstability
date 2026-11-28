import { afterEach, beforeEach, expect, it, vi } from 'vitest'

type Request = { id: number; source: string; format: string }
let workers: FakeWorker[]
class FakeWorker {
  onmessage?: (event: { data: unknown }) => void
  onerror?: (event: { message: string }) => void
  sent: Request[] = []
  terminate = vi.fn()
  constructor() { workers.push(this) }
  postMessage(message: Request) { this.sent.push(message) }
  finish(result: string | Uint8Array = '<svg/>', ok = true) {
    this.onmessage?.({ data: { id: this.sent.at(-1)!.id, ok, result, error: 'bad source' } })
  }
}
beforeEach(() => { workers = []; vi.resetModules(); vi.stubGlobal('Worker', FakeWorker) })
afterEach(() => vi.unstubAllGlobals())
const tick = async () => { await Promise.resolve(); await Promise.resolve() }

it('starts no worker until needed, coalesces identical requests and caches successful previews', async () => {
  const { compileTypstSvg } = await import('./client')
  expect(workers).toHaveLength(0)
  const first = compileTypstSvg('hello', 100, 50)
  const second = compileTypstSvg('hello', 100, 50)
  await tick()
  expect(workers[0].sent).toHaveLength(1)
  workers[0].finish()
  expect(await first).toBe('<svg/>')
  expect(await second).toBe('<svg/>')
  expect(await compileTypstSvg('hello', 100, 50)).toBe('<svg/>')
  expect(workers[0].sent).toHaveLength(1)
})

it('drops 100 obsolete queued edits and prioritizes interactive work over background previews', async () => {
  const { compileTypstSvg, compileTypstPdf } = await import('./client')
  const active = compileTypstSvg('first', 100, 50)
  await tick()
  const background = compileTypstSvg('background', 100, 50, '', '', { priority: 'background' })
  const obsolete: Promise<unknown>[] = []
  for (let i = 0; i < 100; i++) {
    const controller = new AbortController()
    obsolete.push(compileTypstSvg(`old ${i}`, 100, 50, '', '', { signal: controller.signal }).catch((e: Error) => e.name))
    controller.abort()
  }
  const latest = compileTypstSvg('latest', 100, 50)
  const pdf = compileTypstPdf('export', 100, 50)
  await tick()
  expect(workers[0].sent).toHaveLength(1)
  workers[0].finish()
  expect(workers[0].sent.at(-1)?.source).toBe('latest')
  workers[0].finish()
  expect(workers[0].sent.at(-1)?.format).toBe('pdf')
  workers[0].finish(new Uint8Array([1, 2]))
  expect(workers[0].sent.at(-1)?.source).toBe('background')
  workers[0].finish()
  await Promise.all([active, background, latest, pdf])
  expect(await Promise.all(obsolete)).toEqual(Array(100).fill('AbortError'))
  expect(workers[0].sent).toHaveLength(4)
})

it('cancelling one subscriber preserves shared work and invalid input is retryable', async () => {
  const { compileTypstSvg } = await import('./client')
  const controller = new AbortController()
  const first = compileTypstSvg('same', 100, 50, '', '', { signal: controller.signal }).catch((e: Error) => e.name)
  const second = compileTypstSvg('same', 100, 50)
  controller.abort()
  await tick()
  workers[0].finish()
  expect(await first).toBe('AbortError')
  expect(await second).toBe('<svg/>')
  const failed = compileTypstSvg('bad', 100, 50)
  const failure = expect(failed).rejects.toThrow('bad source')
  await tick()
  workers[0].finish('', false)
  await failure
  const retry = compileTypstSvg('bad', 100, 50)
  await tick()
  workers[0].finish()
  expect(await retry).toBe('<svg/>')
})

it('keys the cache by all rendering inputs and bounds retained previews', async () => {
  const { compileTypstSvg } = await import('./client')
  for (let i = 0; i < 34; i++) {
    const result = compileTypstSvg('hello', 100 + i, 50, 'styles', 'none')
    await tick()
    workers[0].finish()
    await result
  }
  const evicted = compileTypstSvg('hello', 100, 50, 'styles', 'none')
  await tick()
  expect(workers[0].sent).toHaveLength(35)
  workers[0].finish()
  await evicted
  for (const [source, width, height, prelude, fill] of [
    ['changed', 100, 50, 'styles', 'none'], ['hello', 100, 51, 'styles', 'none'],
    ['hello', 100, 50, 'new styles', 'none'], ['hello', 100, 50, 'styles', 'red'],
  ] as const) {
    const result = compileTypstSvg(source, width, height, prelude, fill)
    await tick()
    workers[0].finish()
    await result
  }
  expect(workers[0].sent).toHaveLength(39)
})

it('rejects outstanding jobs on worker failure and can create a new worker', async () => {
  const { compileTypstSvg } = await import('./client')
  const first = compileTypstSvg('first', 100, 50)
  const next = compileTypstSvg('next', 100, 50)
  const failures = [expect(first).rejects.toThrow('crashed'), expect(next).rejects.toThrow('crashed')]
  await tick()
  workers[0].onerror?.({ message: 'crashed' })
  await Promise.all(failures)
  const retry = compileTypstSvg('next', 100, 50)
  await tick()
  expect(workers).toHaveLength(2)
  workers[1].finish()
  await retry
})
