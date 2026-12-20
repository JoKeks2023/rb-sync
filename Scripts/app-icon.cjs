// Optional artwork export. Install @resvg/resvg-js@2.6.2 in .build/vector first.
const { Resvg } = require('../.build/vector/node_modules/@resvg/resvg-js')
const fs = require('node:fs')
const svg = fs.readFileSync('Resources/AppIcon.svg', 'utf8')
function chunk(type, data) {
  const header = Buffer.alloc(8)
  header.write(type, 0)
  header.writeUInt32BE(data.length + 8, 4)
  return Buffer.concat([header, data])
}

const sizes = { icp4: 16, icp5: 32, icp6: 64, ic07: 128, ic08: 256, ic09: 512,
                ic10: 1024, ic11: 32, ic12: 64, ic13: 256, ic14: 512 }
const images = Object.entries(sizes).map(([type, value]) => {
  const renderer = new Resvg(svg, { fitTo: { mode: 'width', value } })
  const png = renderer.render().asPng()
  if (process.env.PREVIEW) fs.writeFileSync(`.build/logo${value}.png`, png)
  return chunk(type, png)
})
fs.writeFileSync('Resources/AppIcon.icns', chunk('icns', Buffer.concat(images)))
