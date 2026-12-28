// Draws header-light.png, header-dark.png and social.png in docs/images.
// Run on a Mac, because it uses the system fonts. Install Playwright and
// Chromium first, see website/README.md. Then: node docs/header/build.mjs
import { readFileSync, writeFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = fileURLToPath(new URL('../..', import.meta.url))
const { chromium } = createRequire(resolve(root, 'website/browser.test.cjs'))('playwright')
const icon = readFileSync(resolve(root, 'native/Resources/AppIcon.svg'), 'base64')
const html = readFileSync(new URL('header.html', import.meta.url), 'utf8')
  .replace('ICON_DATA', icon)
const browser = await chromium.launch({ args: ['--force-color-profile=srgb'] })
try {
  for (const name of ['header-light', 'header-dark', 'social']) {
    const social = name === 'social'
    const page = await browser.newPage({
      viewport: { width: 1000, height: social ? 500 : 332 },
      deviceScaleFactor: social ? 1.28 : 2,
      colorScheme: name === 'header-dark' ? 'dark' : 'light',
    })
    await page.setContent(html)
    await page.evaluate(async () => {
      await document.fonts.ready
      await document.querySelector('img').decode()
      const bounds = document.querySelector('p').getBoundingClientRect()
      if (bounds.left < 64 || bounds.right > 952) throw Error('Tagline outside the safe area')
    })
    const png = await page.screenshot({ omitBackground: true })
    if (png.length > (social ? 1000000 : 600000)) throw Error(name + ' is too large')
    writeFileSync(resolve(root, 'docs/images', name + '.png'), png)
    console.log(name, png.length, 'bytes')
    await page.close()
  }
} finally {
  await browser.close()
}
