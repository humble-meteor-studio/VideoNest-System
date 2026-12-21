// Run with Node and playwright-core, with Chrome installed. No network access is needed.
const {chromium} = require('playwright-core')
const {pathToFileURL} = require('node:url')
const path = require('node:path')
const fs = require('node:fs')
const assert = require('node:assert/strict')

async function test() {
  const guide = pathToFileURL(path.join(__dirname, 'index.html')).href
  const browser = await chromium.launch({channel: 'chrome'})
  try {
    const page = await browser.newPage({offline: true})
    const errors = []
    page.on('pageerror', e => errors.push(e.message))
    page.on('request', r => { if (/^https?:/.test(r.url())) errors.push('Remote resource') })
    page.setDefaultTimeout(5000)
    await page.goto(guide)
    assert.deepEqual(errors, [])
    assert.equal(await page.locator('nav details[open]').count(), 0)
    await page.click('#toggle-groups')
    assert.equal(await page.locator('nav details:not([open])').count(), 0)
    await page.click('#toggle-groups')
    assert.equal(await page.locator('nav details[open]').count(), 0)
    const ids = await page.locator('article').evaluateAll(all => all.map(e => e.id))
    for (const [i, id] of ['sources','quotes','routing','check','finished'].entries()) {
      const button = page.locator('.workflow button').nth(i)
      await button.click()
      await page.click('#stage-tools a[href="#'+id+'"]')
      await page.waitForSelector('#'+id+' h1')
      await page.click('header a')
      await page.waitForSelector('#home h1')
      await button.click()
      assert.equal(await page.locator('#stage-tools').isVisible(), false)
    }
    let count = 0
    for (const level of ['Beginner', 'Intermediate', 'Advanced']) {
      await page.selectOption('#difficulty', level)
      const visible = await page.locator('#home .tasks a:visible').evaluateAll(all => all.map(e => e.dataset.level))
      assert(visible.length && visible.every(value => value === level))
      count += visible.length
    }
    assert.equal(count, ids.length)
    await page.selectOption('#difficulty', '')
    for (const [query, expected] of [
      ['client review','deliver'], ['AAF audio','exchange'], ['FCPXML','exchange'],
      ['media protection','settings'], ['open video folder','player'], ['dual mono','channels'], ['automation','enhance'], ['wav stems','routing'], ['Storyboard','storyboard'],
      ['quality control','check'], ['delivery set','delivery-set'], ['dual display','displays'], ['checksum','finished'],
      ['no sound','troubleshooting'], ['laggy 4k','troubleshooting'], ['phone video','social'],
      ['what is a lut','glossary'], ['auto captions','titles'], ['where is my MP4','troubleshooting'],
      ['facial blur','effects'], ['how do I remove a pause?','edit'], ['export cuts','exchange']
    ]) {
      await page.fill('input', query)
      await page.press('input', 'Enter')
      await page.waitForSelector('#'+expected+' h1')
      assert.equal(await page.locator('nav [aria-current]').getAttribute('href'), '#'+expected)
    }
    const checks = await page.evaluate(() => {
      const links = [...document.querySelectorAll('.toc a')]
      for (const key of 'general appearance playback audio subtitles displays files review studio protection keys storage advanced'.split(' ')) {
        const heading = document.getElementById('settings-'+key+'-65')
        assertHeading(heading, key)
      }
      function assertHeading(heading, key) {
        if (!heading?.matches('article#settings h2')) throw Error('Missing Settings link '+key)
      }
      for (const link of links) {
        history.replaceState(null, '', link.hash)
        window.onhashchange()
        const heading = document.getElementById(link.hash.slice(1))
        if (!heading.matches('article:not([hidden]) h2') || heading.getBoundingClientRect().top < 66)
          throw Error('Hidden section '+link.hash)
      }
      return links.length
    })
    for (const width of [1250, 375]) {
      await page.setViewportSize({width, height:800})
      for (const id of ids) {
        await page.evaluate(key => location.hash = key, id)
        await page.waitForSelector('#'+id+' h1')
        await page.evaluate(async key => {
          const article = document.getElementById(key)
          for (const img of article.querySelectorAll('img')) {
            img.loading = 'eager'
            await img.decode()
            if (img.naturalWidth !== Number(img.getAttribute('width')) || img.naturalHeight !== Number(img.getAttribute('height'))) throw Error('Image size '+key)
          }
          if (document.documentElement.scrollWidth > innerWidth) throw Error('Overflow '+key)
          if (article.querySelectorAll('.related a').length < 2) throw Error('Missing related links '+key)
        }, id)
      }
      await page.evaluate(() => location.hash = 'first-movie')
      await page.locator('#first-movie .zoom').first().click()
      if (process.env.GUIDE_SCREENSHOTS) {
        await page.screenshot({path: path.join(process.env.GUIDE_SCREENSHOTS, 'studio-'+width+'.png')})
      }
      await page.click('#marks')
      assert.equal(await page.locator('dialog .pin:visible').count(), 0)
      await page.click('#marks')
      assert(await page.locator('dialog .pin:visible').count())
      await page.click('#size')
      assert(await page.locator('dialog img').evaluate(i => i.clientWidth === i.naturalWidth))
      await page.click('#close')
    }
    console.log(ids.length, 'guides and', checks, 'sections checked offline')
    if (process.argv[2]) {
      const directory = path.resolve(process.argv[2], 'Contents/Resources/UserGuide')
      const files = fs.readdirSync(directory).filter(name => name.endsWith('.html'))
      assert(files.includes('index.html'))
      assert(fs.readFileSync(path.join(directory, 'index.html')).equals(fs.readFileSync(path.join(__dirname,'index.html'))))
      for (const name of files) {
        const id = name === 'index.html' ? 'home' : path.basename(name, '.html')
        await page.goto(pathToFileURL(path.join(directory, name)).href, {waitUntil:'commit'})
        await page.waitForURL(url => url.pathname.endsWith('/index.html') && (url.hash || '#home') === '#'+id)
        await page.waitForSelector('#'+id+' h1')
      }
      console.log(files.length, 'app help entries checked')
    }
    assert.deepEqual(errors, [])
  } finally { await browser.close() }
}
test().catch(error => { console.error(error); process.exitCode = 1 })
