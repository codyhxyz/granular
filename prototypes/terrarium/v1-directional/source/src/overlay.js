import { Matrix4, Vector3 } from 'three'
import { ELEMENTS } from './media.js'

const trim = (n) => (Math.abs(n) < 1e-6 ? 0 : n)

/** Column-major matrix3d with the Y basis negated (three Y-up -> CSS Y-down). */
function cardMatrix3d (e) {
  return `matrix3d(${[
    trim(e[0]), trim(e[1]), trim(e[2]), trim(e[3]),
    trim(-e[4]), trim(-e[5]), trim(-e[6]), trim(-e[7]),
    trim(e[8]), trim(e[9]), trim(e[10]), trim(e[11]),
    trim(e[12]), trim(e[13]), trim(e[14]), trim(e[15]),
  ].join(',')})`
}

/** Camera inverse with the Y row negated. */
function cameraMatrix3d (e) {
  return `matrix3d(${[
    trim(e[0]), trim(-e[1]), trim(e[2]), trim(e[3]),
    trim(e[4]), trim(-e[5]), trim(e[6]), trim(e[7]),
    trim(e[8]), trim(-e[9]), trim(e[10]), trim(e[11]),
    trim(e[12]), trim(-e[13]), trim(e[14]), trim(e[15]),
  ].join(',')})`
}

export class Overlay {
  constructor (root) {
    this.root = root
    this.stage = document.createElement('div')
    this.stage.className = 'overlay-stage'
    this.root.appendChild(this.stage)
    this.cards = []
    this.lastPerspective = -1
    this._m = new Matrix4()
    this._scale = new Vector3()
  }

  resize (count, assignment) {
    while (this.cards.length < count) {
      const el = document.createElement('div')
      el.className = 'card'
      el.innerHTML = `
        <div class="card-inner">
          <header class="card-head">
            <div class="card-slug"><span class="card-index"></span><span class="card-type"></span></div>
            <div class="card-meta"><span>Collected specimen</span><span class="card-dot"></span><span>Live</span></div>
          </header>
          <div class="card-foot">
            <div class="card-rule"></div>
            <h2 class="card-title"></h2>
            <div class="card-descrow"><p class="card-desc"></p></div>
          </div>
        </div>`
      this.stage.appendChild(el)
      this.cards.push(el)
    }
    while (this.cards.length > count) this.stage.removeChild(this.cards.pop())

    this.cards.forEach((el, i) => {
      const specimenIndex = assignment[i]
      const specimen = ELEMENTS[specimenIndex]
      const index = el.querySelector('.card-index')
      index.textContent = `MAT—${String(specimenIndex + 1).padStart(2, '0')}`
      index.style.color = `rgb(${specimen.rgb.join(',')})`
      el.querySelector('.card-type').textContent = specimen.type
      el.querySelector('.card-title').textContent = specimen.name
      el.querySelector('.card-desc').textContent = specimen.note
    })
  }

  syncCamera (camera, perspective, width, height) {
    if (this.lastPerspective !== perspective) {
      this.root.style.perspective = `${perspective}px`
      this.lastPerspective = perspective
    }
    const inv = camera.matrixWorldInverse.elements
    this.stage.style.transform =
      `translateZ(${perspective}px)${cameraMatrix3d(inv)}translate(${width / 2}px,${height / 2}px)`
  }

  hide (index) {
    const el = this.cards[index]
    if (el && el.style.visibility !== 'hidden') el.style.visibility = 'hidden'
  }

  place (index, mesh, width, height) {
    const el = this.cards[index]
    if (!el) return
    mesh.updateWorldMatrix(true, false)
    this._m.copy(mesh.matrixWorld)
    this._scale.setFromMatrixScale(this._m)
    if (this._scale.x === 0 || this._scale.y === 0 || this._scale.z === 0) {
      el.style.visibility = 'hidden'
      return
    }
    this._m.scale(this._scale.set(1 / this._scale.x, 1 / this._scale.y, 1 / this._scale.z))
    el.style.visibility = 'visible'
    if (el.dataset.w !== String(width) || el.dataset.h !== String(height)) {
      el.style.width = `${width}px`
      el.style.height = `${height}px`
      el.dataset.w = String(width)
      el.dataset.h = String(height)
    }
    el.style.transform = `translate(-50%,-50%)${cardMatrix3d(this._m.elements)}`
  }
}
