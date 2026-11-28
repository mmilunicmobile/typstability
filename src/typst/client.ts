type Response =
  | { id: number; ok: true; result: string | Uint8Array }
  | { id: number; ok: false; error: string }

type Options = { signal?: AbortSignal; priority?: 'background' }
type Consumer = { resolve: (value: string | Uint8Array) => void; reject: (reason: Error) => void; cleanup: () => void }
type Job = {
  id: number; key: string; format: 'svg' | 'pdf'; source: string; width: number; height: number
  prelude: string; pageFill?: string; background: boolean; consumers: Set<Consumer>
}

// Keep the library screen idle and allow only one compile into the worker at a
// time. Superseded queued previews can then be discarded before doing WASM work.
let worker: Worker | undefined
let nextId = 0
let active: Job | undefined
const queue: Job[] = []
const jobs = new Map<string, Job>()
const previews = new Map<string, string>()
let cachedCharacters = 0
const MAX_CACHE_CHARACTERS = 2_000_000
const MAX_CACHE_ENTRIES = 32

function cachePreview(key: string, svg: string) {
  if (key.length + svg.length > MAX_CACHE_CHARACTERS) return
  previews.set(key, svg)
  cachedCharacters += key.length + svg.length
  while (previews.size > MAX_CACHE_ENTRIES || cachedCharacters > MAX_CACHE_CHARACTERS) {
    const oldest = previews.keys().next().value!
    cachedCharacters -= oldest.length + previews.get(oldest)!.length
    previews.delete(oldest)
  }
}

function getWorker() {
  if (worker) return worker
  worker = new Worker(new URL('./typst.worker.ts', import.meta.url), { type: 'module' })
  worker.onmessage = (event: MessageEvent<Response>) => {
    const response = event.data
    if (!active || response.id !== active.id) return
    const job = active
    jobs.delete(job.key)
    active = undefined
    if (response.ok && job.format === 'svg') cachePreview(job.key, response.result as string)
    for (const consumer of job.consumers) {
      consumer.cleanup()
      if (response.ok) consumer.resolve(response.result)
      else consumer.reject(new Error(response.error))
    }
    pump()
  }
  worker.onerror = (event) => {
    const error = new Error(event.message || 'The Typst worker stopped unexpectedly.')
    for (const job of jobs.values()) for (const consumer of job.consumers) {
      consumer.cleanup()
      consumer.reject(error)
    }
    jobs.clear()
    queue.length = 0
    active = undefined
    worker?.terminate()
    worker = undefined
  }
  return worker
}

function pump() {
  if (active) return
  const index = queue.findIndex((job) => !job.background)
  const job = queue.splice(index < 0 ? 0 : index, 1)[0]
  if (!job) return
  active = job
  const { id, format, source, width, height, prelude, pageFill } = job
  try {
    getWorker().postMessage({ id, format, source, width, height, prelude, pageFill })
  } catch (error) {
    jobs.delete(job.key)
    active = undefined
    for (const consumer of job.consumers) {
      consumer.cleanup()
      consumer.reject(error instanceof Error ? error : new Error(String(error)))
    }
    queueMicrotask(pump)
  }
}

function compile(format: 'svg' | 'pdf', source: string, width: number, height: number, prelude: string, pageFill: string | undefined, options: Options) {
  const { signal } = options
  if (signal?.aborted) return Promise.reject(new DOMException('Preview superseded', 'AbortError'))
  const key = JSON.stringify([format, source, width, height, prelude, pageFill ?? ''])
  const cached = previews.get(key)
  if (format === 'svg' && cached !== undefined) {
    previews.delete(key)
    previews.set(key, cached)
    return Promise.resolve(cached)
  }
  return new Promise<string | Uint8Array>((resolve, reject) => {
    let job = jobs.get(key)
    if (!job) {
      job = { id: ++nextId, key, format, source, width, height, prelude, pageFill,
        background: options.priority === 'background', consumers: new Set() }
      jobs.set(key, job)
      queue.push(job)
    }
    if (options.priority !== 'background') job.background = false
    const current = job
    const abort = () => {
      current.consumers.delete(consumer)
      consumer.cleanup()
      reject(new DOMException('Preview superseded', 'AbortError'))
      if (!current.consumers.size && active !== current) {
        queue.splice(queue.indexOf(current), 1)
        jobs.delete(key)
      }
    }
    const consumer: Consumer = { resolve, reject, cleanup: () => signal?.removeEventListener('abort', abort) }
    current.consumers.add(consumer)
    signal?.addEventListener('abort', abort, { once: true })
    queueMicrotask(pump)
  })
}

export async function compileTypstSvg(source: string, width: number, height: number, prelude = '', pageFill?: string, options: Options = {}) {
  return compile('svg', source, width, height, prelude, pageFill, options) as Promise<string>
}

export async function compileTypstPdf(source: string, width: number, height: number, prelude = '', pageFill?: string) {
  return compile('pdf', source, width, height, prelude, pageFill, {}) as Promise<Uint8Array>
}
