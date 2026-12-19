const canvas = document.querySelector('canvas')
const ctx = canvas.getContext('2d')

// Sample a twisted ribbon with denser, brighter dots along the folds.
function drawWave() {
  const scale = Math.min(devicePixelRatio, 2)
  const w = canvas.clientWidth, h = canvas.clientHeight
  canvas.width = w * scale
  canvas.height = h * scale
  ctx.scale(scale, scale)
  ctx.globalCompositeOperation = 'lighter'
  const glow = ctx.createRadialGradient(w*.52,h*.5,0,w*.52,h*.5,w*.42)
  glow.addColorStop(0,'#ff44001c')
  glow.addColorStop(1,'#ff440000')
  ctx.fillStyle = glow
  ctx.fillRect(0,0,w,h)
  for(let i=0;i<240;i++){
    const x=i/240
    const envelope=Math.sin(Math.PI*x)**1.6
    for(let j=0;j<76;j++){
      const depth=j/75
      const phase=x*11-depth*3.6
      const y=.5+envelope*(.36*Math.sin(phase)+.055*Math.cos(x*21+depth*4))
      const highlight=Math.abs(Math.sin(phase))**6
      ctx.fillStyle='rgba(255,'+(72+depth*48+highlight*40)+',42,'+envelope*(.26+depth*.46+highlight*.24)+')'
      ctx.beginPath()
      ctx.arc(x*w,y*h,(.48+depth*.93)*Math.min(1,w/690),0,Math.PI*2)
      ctx.fill()
    }
  }
}
new ResizeObserver(drawWave).observe(canvas)

