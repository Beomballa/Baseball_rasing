// Produce a self-contained copy from the same page and assets used by the browser.
const fs = require('node:fs')
const path = require('node:path')
const read = file => fs.readFileSync(path.join(__dirname, file))
const source = file => read(file).toString('utf8')
const embed = (file, mime) => `data:${mime};base64,${read(file).toString('base64')}`
const license = source('../../BM/Resources/Assets.xcassets/ManagementPixelLicenseV59.dataset/OFL.txt')
const art = {}
for (const [key, file] of Object.entries(require('./art.js'))) {
  art[key] = embed(file, file.endsWith('.jpg') ? 'image/jpeg' : 'image/png')
}
const html = source('index.html')
  .replace('<style>', () => `<style>/* ${license} */`)
  .replace(/url\("([^"]+\.ttf)"\)/, (_, file) => `url(${embed(file, 'font/ttf')})`)
  .replace(/<link rel="stylesheet" href="([^"]+)">/g, (_, file) => `<style>\n${source(file)}</style>`)
  .replace(/<script src="([^"]+)"><\/script>/g, (_, file) => {
    const js = file === 'art.js' ? 'const raw = ' + JSON.stringify(art) : source(file)
    return `<script>\n${js}\n</script>`
  })
fs.writeFileSync(path.join(__dirname, 'standalone.html'), html)
