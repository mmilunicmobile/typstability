import { describe, expect, it } from 'vitest'
import { TYPST_TOP_HEADROOM, wrapSource } from './source'

describe('Typst box headroom', () => {
  it('adds non-collapsing space and increases page height without reducing usable box height', () => {
    const result = wrapSource('Hello', '#let brand = blue', 100, 50)
    expect(TYPST_TOP_HEADROOM).toBe(20)
    expect(result).toContain('#let brand = blue')
    expect(result).toContain('width: 100pt, height: 70pt, margin: 0pt')
    expect(result).toContain('#v(20pt, weak: false)\nHello')
    expect(result).toContain('height: 100%, clip: true')
  })

  it('preserves headroom even for a very small box', () => {
    expect(wrapSource('', '', 1, 0.2)).toContain('height: 20.2pt')
    expect(wrapSource('', '', 1, 0.2)).toContain('#v(20pt, weak: false)')
  })
})

describe('Typst box fill', () => {
  it('defaults to white and lets the Prelude change fill without changing box geometry', () => {
    const result = wrapSource('Hello', '#set page(fill: red)', 100, 50)
    expect(result).toContain('#set page(fill: white)')
    expect(result.indexOf('#set page(fill: white)')).toBeLessThan(result.indexOf('#set page(fill: red)'))
    expect(result.indexOf('#set page(fill: red)')).toBeLessThan(result.indexOf('#set page(width: 100pt, height: 70pt'))
    expect(result).not.toContain('fill: none')
  })

  it('applies a per-box Typst expression after the Prelude', () => {
    const result = wrapSource('Hello', '#set page(fill: red)', 100, 50, 'rgb("#f5f0e6")')
    expect(result).toContain('#set page(fill: rgb("#f5f0e6"))')
    expect(result.indexOf('#set page(fill: rgb("#f5f0e6"))')).toBeGreaterThan(result.indexOf('#set page(fill: red)'))
    expect(wrapSource('Hello', '', 100, 50, 'none')).toContain('#set page(fill: none)')
  })
})
