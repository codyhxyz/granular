// Regenerates the GitHub social preview card (docs/social.jpg).
//
// GitHub wants 1280x640 and caps the upload at 1MB, so this captures at 2x for
// crisp text and encodes JPEG rather than PNG -- a 2560x1280 PNG of this scene
// lands around 5MB and gets rejected. Same settle-then-shoot discipline as
// hero.mjs: shoot too early and the clips are still on their first, black frame.
import { stat } from 'node:fs/promises'
import { launch, DEFAULT_URL } from './lib/cdp.mjs'

const out = process.argv[2] ?? 'docs/social.jpg'

const page = await launch({
  port: 9338,
  url: DEFAULT_URL,
  wait: 12000,
  viewport: { width: 1280, height: 640, deviceScaleFactor: 2 },
})

// Offset the grid so the card reads as a slice of something unbounded rather
// than a centred, countable set of tiles, and drop the debug chrome.
await page.evalJs(`(() => {
  window.__ilg.controls.scrollX.jump(-120);
  window.__ilg.controls.scrollY.jump(-70);
  document.getElementById('hud').style.display = 'none';
  document.getElementById('legend').style.display = 'none';
})()`)
await page.sleep(1500)

const playing = await page.evalJs(`window.__ilg.items.filter((i) => i.video && !i.video.paused).length`)
await page.screenshot(out, { format: 'jpeg', quality: 90 })

const { size } = await stat(out)
console.log(`${playing} clips playing`)
console.log(`social -> ${out} (${(size / 1024 / 1024).toFixed(2)} MB, GitHub caps at 1 MB)`)
await page.close(size > 1024 * 1024 ? 1 : 0)
