import {
  CanvasTexture, SRGBColorSpace, EquirectangularReflectionMapping,
  LinearFilter, LinearMipmapLinearFilter,
} from 'three'
import { HDRLoader } from 'three/addons/loaders/HDRLoader.js'

export const ELEMENTS = [
  { name: 'Stone', type: 'Static solid', rgb: [96, 94, 90], note: 'A full cabinet specimen of immovable rock.' },
  { name: 'Sand', type: 'Granular solid', rgb: [214, 184, 112], note: 'A whole tank of grains, heaped under gravity.' },
  { name: 'Water', type: 'Liquid', rgb: [48, 108, 208], note: 'A clear blue volume finding its level.' },
  { name: 'Oil', type: 'Viscous liquid', rgb: [74, 54, 30], note: 'A deep amber volume, slower than water.' },
  { name: 'Lava', type: 'Molten liquid', rgb: [226, 88, 26], note: 'A tank of glowing, slow-moving melt.' },
  { name: 'Fire', type: 'Reactive', rgb: [255, 214, 92], note: 'A captured volume of living flame.' },
  { name: 'Smoke', type: 'Gas', rgb: [168, 164, 170], note: 'A dense suspended specimen of smoke.' },
  { name: 'Steam', type: 'Gas', rgb: [206, 224, 236], note: 'A bright tank filled with rising vapour.' },
  { name: 'Plant', type: 'Living solid', rgb: [68, 158, 66], note: 'A collected mass still growing in its case.' },
  { name: 'Ash', type: 'Granular residue', rgb: [142, 136, 132], note: 'A soft cabinet mound of cooled residue.' },
]

const TAU = Math.PI * 2
const hash = (n) => ((Math.sin(n * 127.1) * 43758.5453) % 1 + 1) % 1
const rgba = (rgb, a = 1) => `rgba(${rgb[0]},${rgb[1]},${rgb[2]},${a})`

function background (ctx, w, h, rgb) {
  const g = ctx.createLinearGradient(0, 0, w, h)
  g.addColorStop(0, `rgb(${rgb.map(v => Math.round(v * 0.24)).join(',')})`)
  g.addColorStop(0.55, `rgb(${rgb.map(v => Math.round(v * 0.11)).join(',')})`)
  g.addColorStop(1, '#03050b')
  ctx.fillStyle = g
  ctx.fillRect(0, 0, w, h)
}

function wave (ctx, y, w, amp, t, phase = 0) {
  ctx.beginPath()
  ctx.moveTo(0, y)
  for (let x = 0; x <= w; x += 8) {
    ctx.lineTo(x, y + Math.sin(x / 62 + t + phase) * amp + Math.sin(x / 23 - t * 0.7) * amp * 0.25)
  }
  ctx.lineTo(w, 576)
  ctx.lineTo(0, 576)
  ctx.closePath()
}

function grains (ctx, spec, t, ash = false) {
  const [w, h] = [768, 576]
  background(ctx, w, h, spec.rgb)
  const peak = ash ? h * 0.29 : h * 0.16
  const edge = ash ? h * 0.52 : h * 0.42
  const g = ctx.createLinearGradient(0, peak, 0, h)
  g.addColorStop(0, rgba(spec.rgb, 0.9))
  g.addColorStop(1, rgba(spec.rgb.map(v => v * 0.38), 1))
  ctx.fillStyle = g
  ctx.beginPath()
  ctx.moveTo(0, edge)
  ctx.quadraticCurveTo(w * 0.2, edge - 24, w * 0.43, peak)
  ctx.quadraticCurveTo(w * 0.66, edge - 80, w, edge + 8)
  ctx.lineTo(w, h); ctx.lineTo(0, h); ctx.closePath(); ctx.fill()
  for (let i = 0; i < 1800; i += 1) {
    const x = hash(i + 11) * w
    const curve = x < w * 0.43
      ? edge + (peak - edge) * (x / (w * 0.43))
      : peak + (edge + 8 - peak) * ((x - w * 0.43) / (w * 0.57))
    const y = curve + hash(i + 67) * (h - curve)
    const a = 0.12 + hash(i + 91) * 0.45
    ctx.fillStyle = hash(i) > 0.5 ? `rgba(255,245,215,${a})` : `rgba(35,28,22,${a})`
    const s = ash ? 1 + hash(i + 7) * 2 : 1.2 + hash(i + 7) * 3
    ctx.fillRect(x, y, s, s)
  }
  for (let i = 0; i < 18; i += 1) {
    const x = w * 0.43 + Math.sin(t * 0.45 + i * 2.17) * (12 + i * 1.8)
    const y = peak - 20 - i * 9 + ((t * 16 + i * 29) % 70)
    ctx.fillStyle = rgba(spec.rgb, Math.max(0, 0.65 - i / 30))
    ctx.fillRect(x, y, 2.5, 2.5)
  }
}

function liquid (ctx, spec, t, kind) {
  const [w, h] = [768, 576]
  background(ctx, w, h, spec.rgb)
  const top = kind === 'oil' ? 112 : kind === 'lava' ? 138 : 96
  const amp = kind === 'oil' ? 7 : kind === 'lava' ? 13 : 11
  wave(ctx, top, w, amp, t * (kind === 'oil' ? 0.35 : 0.8))
  const g = ctx.createLinearGradient(0, top, 0, h)
  if (kind === 'lava') {
    g.addColorStop(0, '#ffb227'); g.addColorStop(0.22, '#f05a18'); g.addColorStop(1, '#67150c')
  } else {
    g.addColorStop(0, rgba(spec.rgb.map(v => Math.min(255, v * 1.5)), 0.95))
    g.addColorStop(1, rgba(spec.rgb.map(v => v * 0.26), 1))
  }
  ctx.fillStyle = g; ctx.fill()
  for (let i = 0; i < 55; i += 1) {
    const x = hash(i + 4) * w
    const y = top + 35 + hash(i + 30) * (h - top - 60)
    const r = 3 + hash(i + 50) * (kind === 'lava' ? 18 : 8)
    const pulse = 0.45 + 0.55 * Math.sin(t * (0.6 + hash(i) * 1.2) + i)
    ctx.beginPath(); ctx.arc(x, y, r, 0, TAU)
    ctx.fillStyle = kind === 'lava' ? `rgba(255,220,62,${0.08 + pulse * 0.32})` : `rgba(255,255,255,${0.025 + pulse * 0.06})`
    ctx.fill()
  }
  ctx.strokeStyle = 'rgba(255,255,255,.32)'; ctx.lineWidth = 2
  ctx.beginPath()
  for (let x = 0; x <= w; x += 8) {
    const y = top + Math.sin(x / 62 + t * (kind === 'oil' ? 0.35 : 0.8)) * amp + Math.sin(x / 23 - t * 0.55) * amp * 0.25
    x ? ctx.lineTo(x, y) : ctx.moveTo(x, y)
  }
  ctx.stroke()
}

function stone (ctx, spec) {
  const [w, h] = [768, 576]
  background(ctx, w, h, spec.rgb)
  ctx.fillStyle = '#5f5d59'; ctx.fillRect(0, 66, w, h)
  for (let i = 0; i < 85; i += 1) {
    const x = hash(i) * w
    const y = 70 + hash(i + 32) * (h - 70)
    const r = 26 + hash(i + 80) * 65
    ctx.beginPath()
    for (let k = 0; k < 7; k += 1) {
      const a = TAU * k / 7
      const rr = r * (0.72 + hash(i * 9 + k) * 0.38)
      const px = x + Math.cos(a) * rr
      const py = y + Math.sin(a) * rr * 0.7
      k ? ctx.lineTo(px, py) : ctx.moveTo(px, py)
    }
    ctx.closePath()
    const v = 62 + Math.round(hash(i + 99) * 65)
    ctx.fillStyle = `rgb(${v},${v - 2},${v - 5})`; ctx.fill()
    ctx.strokeStyle = 'rgba(15,15,17,.42)'; ctx.lineWidth = 3; ctx.stroke()
  }
}

function gas (ctx, spec, t, steam = false) {
  const [w, h] = [768, 576]
  background(ctx, w, h, spec.rgb)
  ctx.globalCompositeOperation = 'screen'
  for (let i = 0; i < 105; i += 1) {
    const drift = Math.sin(t * (0.15 + hash(i) * 0.18) + i) * 40
    const x = hash(i + 10) * w + drift
    const y = ((hash(i + 24) * h - t * (7 + hash(i) * 13)) % (h + 180) + h + 180) % (h + 180) - 90
    const r = 30 + hash(i + 42) * 110
    const g = ctx.createRadialGradient(x, y, 0, x, y, r)
    const alpha = steam ? 0.17 : 0.11
    g.addColorStop(0, rgba(spec.rgb, alpha + hash(i) * alpha))
    g.addColorStop(0.45, rgba(spec.rgb, alpha * 0.55))
    g.addColorStop(1, rgba(spec.rgb, 0))
    ctx.fillStyle = g; ctx.fillRect(x - r, y - r, r * 2, r * 2)
  }
  ctx.globalCompositeOperation = 'source-over'
}

function fire (ctx, spec, t) {
  const [w, h] = [768, 576]
  background(ctx, w, h, [150, 45, 12])
  ctx.globalCompositeOperation = 'screen'
  for (let i = 0; i < 72; i += 1) {
    const x = (i + 0.5) * w / 72
    const sway = Math.sin(t * (1.8 + hash(i) * 2) + i) * 20
    const flameH = 150 + hash(i + 7) * 390
    const baseW = 18 + hash(i + 21) * 42
    const g = ctx.createLinearGradient(0, h, 0, h - flameH)
    g.addColorStop(0, 'rgba(255,245,165,.96)')
    g.addColorStop(0.28, 'rgba(255,171,32,.85)')
    g.addColorStop(0.7, 'rgba(239,65,12,.46)')
    g.addColorStop(1, 'rgba(100,10,2,0)')
    ctx.fillStyle = g
    ctx.beginPath(); ctx.moveTo(x - baseW, h)
    ctx.quadraticCurveTo(x + sway * 0.3, h - flameH * 0.5, x + sway, h - flameH)
    ctx.quadraticCurveTo(x + baseW + sway * 0.2, h - flameH * 0.36, x + baseW, h)
    ctx.closePath(); ctx.fill()
  }
  ctx.globalCompositeOperation = 'source-over'
}

function plant (ctx, spec, t) {
  const [w, h] = [768, 576]
  background(ctx, w, h, spec.rgb)
  ctx.fillStyle = '#173a19'; ctx.fillRect(0, h * 0.72, w, h)
  for (let i = 0; i < 220; i += 1) {
    const x = hash(i + 3) * w
    const base = h * (0.35 + hash(i + 8) * 0.67)
    const len = 45 + hash(i + 13) * 230
    const sway = Math.sin(t * (0.25 + hash(i) * 0.4) + i) * 13
    const y = Math.max(24, base - len)
    ctx.strokeStyle = `rgba(45,110,38,${0.35 + hash(i) * 0.5})`; ctx.lineWidth = 2 + hash(i + 9) * 5
    ctx.beginPath(); ctx.moveTo(x, base); ctx.quadraticCurveTo(x + sway * 0.4, (base + y) / 2, x + sway, y); ctx.stroke()
    ctx.save(); ctx.translate(x + sway, y); ctx.rotate(-0.8 + hash(i + 44) * 1.6)
    ctx.scale(1, 0.5); ctx.beginPath(); ctx.arc(0, 0, 9 + hash(i + 70) * 24, 0, TAU)
    const v = 95 + Math.round(hash(i + 18) * 95)
    ctx.fillStyle = `rgba(55,${v},48,.88)`; ctx.fill(); ctx.restore()
  }
}

function makeTank (spec, index) {
  const canvas = document.createElement('canvas')
  canvas.width = 768; canvas.height = 576
  const ctx = canvas.getContext('2d', { alpha: false })
  const texture = new CanvasTexture(canvas)
  texture.colorSpace = SRGBColorSpace
  texture.minFilter = LinearMipmapLinearFilter
  texture.magFilter = LinearFilter
  let lastFrame = -1
  const draw = (t) => {
    const frame = Math.floor(t * 12)
    if (frame === lastFrame) return
    lastFrame = frame
    switch (spec.name) {
      case 'Stone': stone(ctx, spec); break
      case 'Sand': grains(ctx, spec, t); break
      case 'Ash': grains(ctx, spec, t, true); break
      case 'Water': liquid(ctx, spec, t, 'water'); break
      case 'Oil': liquid(ctx, spec, t, 'oil'); break
      case 'Lava': liquid(ctx, spec, t, 'lava'); break
      case 'Fire': fire(ctx, spec, t); break
      case 'Smoke': gas(ctx, spec, t); break
      case 'Steam': gas(ctx, spec, t, true); break
      case 'Plant': plant(ctx, spec, t); break
    }
    texture.needsUpdate = true
  }
  draw(index * 0.31)
  return { texture, width: canvas.width, height: canvas.height, video: null, update: draw, spec }
}

function proceduralEnv () {
  const c = document.createElement('canvas')
  c.width = 1024; c.height = 512
  const ctx = c.getContext('2d')
  const bg = ctx.createLinearGradient(0, 0, 0, c.height)
  bg.addColorStop(0, '#737984'); bg.addColorStop(0.45, '#2b2f36'); bg.addColorStop(1, '#08090c')
  ctx.fillStyle = bg; ctx.fillRect(0, 0, c.width, c.height)
  for (const [x, y, r, a] of [[180, 100, 230, 1], [600, 80, 270, .8], [900, 150, 170, .65]]) {
    const g = ctx.createRadialGradient(x, y, 0, x, y, r)
    g.addColorStop(0, `rgba(255,255,255,${a})`); g.addColorStop(1, 'rgba(255,255,255,0)')
    ctx.fillStyle = g; ctx.fillRect(x - r, y - r, r * 2, r * 2)
  }
  const texture = new CanvasTexture(c)
  texture.mapping = EquirectangularReflectionMapping
  texture.colorSpace = SRGBColorSpace
  return texture
}

export async function loadEnvironment () {
  try {
    const texture = await new HDRLoader().loadAsync('/media/studio_small_03_1k.hdr')
    texture.mapping = EquirectangularReflectionMapping
    return texture
  } catch {
    return proceduralEnv()
  }
}

export async function loadMedia (_tier, onProgress = () => {}) {
  const items = ELEMENTS.map((spec, index) => {
    const item = makeTank(spec, index)
    onProgress((index + 1) / ELEMENTS.length)
    return item
  })
  return { items, manifest: {} }
}

export function mediaSize (item) {
  return { width: item.width, height: item.height }
}
