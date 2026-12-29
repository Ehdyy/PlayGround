#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="${PROJECT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
RUNTIME_DIR="${RUNTIME_DIR:-/home/runner/work/_temp/omgithub-runtime}"
: "${CAPTURE_URL:?Set CAPTURE_URL to the exact preview URL.}"
: "${CAPTURE_DIR:?Set CAPTURE_DIR to the evidence output directory.}"
export PROJECT_DIR CAPTURE_URL CAPTURE_DIR RUNTIME_DIR

run() { /usr/bin/time -p "$@"; }
run mkdir -p "$CAPTURE_DIR"
run node --input-type=module <<'NODE'
import { createRequire } from 'node:module'
import { mkdirSync } from 'node:fs'
import { join } from 'node:path'

const runtime = join(process.env.HOME, '.local/share/omgithub-playwright')
if (process.platform === 'linux') process.env.DISPLAY ||= ':' + (await import('node:fs')).readFileSync(join(runtime, 'display'), 'utf8').trim()
const require = createRequire(join(runtime, 'package.json'))
const { chromium } = require('playwright')
const config = JSON.parse((await import('node:fs')).readFileSync(join(runtime, process.platform === 'darwin' ? 'metal.json' : 'linux.json'), 'utf8'))
const url = process.env.CAPTURE_URL
const output = process.env.CAPTURE_DIR
mkdirSync(output, { recursive: true })
let browser
let exitCode = 0
const temporary = error => Object.assign(error instanceof Error ? error : new Error(String(error)), { exitCode: 75 })
try {
  browser = await chromium.launch({ ...config.browser.launchOptions, timeout: 30000 }).catch(error => { throw temporary(error) })
  for (const [name, width, height] of [['desktop', 1280, 900], ['mobile', 390, 844]]) {
    const page = await browser.newPage({ viewport: { width, height }, deviceScaleFactor: 1 }).catch(error => { throw temporary(error) })
    page.setDefaultTimeout(30000)
    const pageErrors = []
    const failedResponses = []
    page.on('pageerror', error => pageErrors.push(error.message))
    page.on('response', response => {
      if (response.status() >= 400 && new URL(response.url()).origin === new URL(url).origin) {
        failedResponses.push(`${response.status()} ${response.url()}`)
      }
    })
    let response
    try {
      response = await page.goto(url, { waitUntil: 'load', timeout: 45000 })
    } catch (error) {
      await page.close().catch(() => {})
      throw temporary(`Navigation/browser infrastructure failure: ${error.message}`)
    }
    if (!response?.ok()) {
      const status = response?.status()
      await page.close().catch(() => {})
      if (!response || [408, 425, 429, 500, 502, 503, 504].includes(status)) {
        throw temporary(`Preview temporarily unavailable (HTTP ${status ?? 'no response'}).`)
      }
      throw new Error(`Preview returned HTTP ${status}.`)
    }
    try {
      await page.locator('body').waitFor({ state: 'visible' })
      await page.waitForFunction(() => document.fonts.status === 'loaded' && (document.body.innerText.trim().length > 0 || document.body.querySelector('canvas,svg,img,video,[role="application"]')))
      await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))))
      await page.waitForTimeout(500)
      if (pageErrors.length) throw new Error(`JavaScript rendering error: ${pageErrors.join('; ')}`)
      if (failedResponses.length) throw new Error(`Failed same-origin resource(s): ${failedResponses.join('; ')}`)
      await page.screenshot({ path: join(output, `final-${name}.png`), fullPage: false, timeout: 30000 })
      console.log(`Saved ${join(output, `final-${name}.png`)} (${width}x${height})`)
    } catch (error) {
      if (error.name === 'TimeoutError' || !browser.isConnected()) throw temporary(error)
      throw error
    } finally {
      await page.close().catch(() => {})
    }
  }
} catch (error) {
  console.error(error)
  exitCode = error.exitCode || 1
} finally {
  try { await browser?.close() } catch (error) { console.error(error); exitCode ||= 75 }
}
process.exitCode = exitCode
NODE
