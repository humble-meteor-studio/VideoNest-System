const $ = selector => document.querySelector(selector)
const pages = [...document.querySelectorAll('article')]
const search = $('input'), menu = $('#menu'), nav = $('nav'), dialog = $('dialog')
for (const img of document.querySelectorAll('[data-copy]')) img.src = document.getElementById(img.dataset.copy).src
const aliases = {
  'deliver-send-a-local-review-copy-and-collect-timed-comments':'client review comments feedback offline review json',
  'exchange-send-sound-for-mixing-with-aaf-beta':'AAF audio dry printed handles',
  'exchange-send-a-multitrack-timeline':'FCPXML OTIO export cuts timeline transfer',
  'player-start-from-home':'open video folder watch',
  'channels-separate-two-microphones':'two microphones dual mono interview audio left right one side',
  'enhance-record-a-volume-change':'clip automation record fader touch latch write',
  'displays-show-clean-video-on-a-second-screen':'dual display second monitor clean video output HDMI',
  'delivery-set-compare-landscape-and-portrait':'compare 16:9 and 9:16 delivery set aspect ratio landscape portrait',
  'routing-export-wav-stems':'export wav stems tracks audio file',
  'check-resolve-a-finding':'quality control warnings blocker accept reopen inspect',
  'studio-choose-guided-or-free':'guided edit intelligent guidance reset suggestions',
  'finished-verify-a-saved-file':'verify receipt checksum exported movie finished',
  'troubleshooting-no-sound-in-the-movie':'silent audio missing no sound exported video muted',
  'troubleshooting-captions-are-missing-from-the-mp4':'subtitles missing not showing captions export',
  'troubleshooting-preview-playback-is-choppy':'laggy slow stuttering lag 4k playback',
  'troubleshooting-black-bars-or-cropped-faces':'black bars zoomed in cut off edges',
  'troubleshooting-i-saved-a-project-but-cannot-find-the-movie':'where is mp4 cannot find saved export location',
  'social-start-a-vertical-project':'make vertical video phone portrait shorts reels tiktok instagram youtube 9:16 social media',
  'glossary-timing-and-cuts':'what is a ripple delete',
  'glossary-media-and-projects':'what is a proxy',
  'glossary-picture-and-color':'what is a lut keyframe',
  'projects-reconnect-missing-media':'offline missing files relink lost footage',
  'effects-follow-a-moving-face-or-license-plate':'facial blur faces hide censor pixelate number plate privacy',
  'titles-generate-subtitles-from-speech':'auto captions automatic subtitles transcribe transcription speech to text',
  'edit-cut-out-a-pause':'remove pause delete middle section unwanted part video',
  'audio-lower-music-automatically-during-speech':'duck background music voice volume',
  'deliver-export-an-mp4':'save video file movie export mp4 render share',
  'speed-slow-the-middle-of-a-shot':'speed ramp slow motion',
  'assembly-synchronize-two-to-four-cameras':'multicam sync angles',
  'sources-import-and-organize-project-media':'bins folders media library',
  'recording-record-a-voice-over':'microphone voiceover record narration',
  'quick-choose-a-clip-and-mark-a-selection':'trim video quick edit'
}
// Route common user questions to the action that answers them.
const queries = {
  'review': ['review','folder review','review a folder','rate videos'],
  'review-what-happens-when-i-finish-reviewing-a-folder': [
    'review finished','review summary','what happens after review','first pass complete',
    'pass finished','filtered pass finished','resume a pass','resume review','after done','finish review'],
  'review-start-a-project-from-whole-takes': ['keep my clips','kept videos','edit keepers'],
  'review-restore-a-move-or-clear-history': ['get my files back','restore files','undo trash'],
  'player-play-skim-and-compare-takes': ['quick review','play samples'],
  'sources-rate-unrated-clips-in-studio': ['studio review','01 media review','rate clips'],
  'glossary-which-review-do-i-need': ['what is review','which review'],
  'deliver-export-an-mp4': ['save as mp4','save mp4','export mp4','make an mp4','save video'],
  'troubleshooting-only-hevc-is-available-in-delivery-set': ['why only hevc','only hevc'],
  'studio': ['what changed in studio','find a studio tool'],
  'first-trim': ['trim','one clip','trim one video','cut a clip','five second clip'],
  'first-movie': ['practice files','practice videos','practice package','join two shots'],
  'layout-reuse-your-track-layout': ['new from template','use layout from project'],
  'proxies': ['proxy','create proxies'],
  'shortcuts': ['keyboard shortcuts'],
  'audio-check-true-peak-after-encoding': ['check loudness after encoding','true peak','dbtp']
}
const sections = []
const level = $('#difficulty')
level.onchange = () => {
  for (const list of document.querySelectorAll('#home .tasks')) {
    for (const card of list.children) card.hidden = !!level.value && level.value !== card.dataset.level
    list.previousElementSibling.hidden = list.hidden = !list.querySelector('a:not([hidden])')
  }
}
level.onchange()
for (const page of pages) {
  const title = page.querySelector('h1').textContent
  for (const heading of page.querySelectorAll('h1,h2')) {
    const top = heading.tagName === 'H1'
    const text = heading.textContent
    let body = ''
    for (let el=heading.nextElementSibling; el && !el.matches('h2,figure,.toc,.related'); el=el.nextElementSibling)
      body += ' ' + el.textContent.trim().replace(/\s+/g,' ')
    sections.push({id: top ? page.id : heading.id, title, text, body,
      keywords: top ? page.dataset.tags : aliases[heading.id] || ''})
  }
}
const groups = [...nav.querySelectorAll('details')]
const toggleGroups = $('#toggle-groups')
function updateGroupButton() {
  const expanded = groups.every(group => group.open)
  toggleGroups.querySelector('span').textContent = expanded ? 'Collapse all' : 'Expand all'
  toggleGroups.querySelector('path').setAttribute('d', expanded
    ? 'M6 3l6 6 6-6M6 21l6-6 6 6'
    : 'M6 9l6-6 6 6M6 15l6 6 6-6')
}
for (const group of groups) group.addEventListener('toggle', updateGroupButton)
toggleGroups.onclick = () => {
  const expand = groups.some(group => !group.open)
  for (const group of groups) group.open = expand
  nav.scrollTop = 0
  updateGroupButton()
}
function showActiveLink() {
  const active = nav.querySelector('[aria-current]')
  if (active?.getClientRects().length) active.scrollIntoView({block:'nearest'})
}
function toggleMenu(open) {
  nav.classList.toggle('open',open)
  menu.setAttribute('aria-expanded',String(open))
  if (open) showActiveLink()
}
menu.onclick = () => toggleMenu(!nav.classList.contains('open'))
const previousLinks = {
  'review-resume-a-pass':'review-what-happens-when-i-finish-reviewing-a-folder',
  'audio-check-loudness-after-encoding':'audio-check-true-peak-after-encoding',
  'glossary-studio-9-at-a-glance':'glossary-studio-at-a-glance'
}
function render() {
  toggleMenu(false)
  const term = search.value.trim().toLowerCase()
  const anchor = location.hash.slice(1)
  const target = document.getElementById(Object.hasOwn(previousLinks,anchor) ? previousLinks[anchor] : anchor)
  const page = term ? $('#results') : target?.closest('article') || $('#home')
  for (const item of [$('#home'),$('#results'),...pages]) item.hidden = item !== page
  for (const link of nav.querySelectorAll('a')) {
    if(link.hash === '#'+page.id) link.setAttribute('aria-current','page')
    else link.removeAttribute('aria-current')
  }
  document.title = page.querySelector('h1').textContent + ' · VideoNest User Guide'
  $('#trail').hidden = !page.matches('article')
  if (page.matches('article')) {
    $('#trail span').textContent = page.querySelector('h1').textContent
    $('#trail .level').textContent = page.dataset.level
  }
  const currentGroup = nav.querySelector('[aria-current]')?.closest('details')
  if (currentGroup) currentGroup.open = true
  showActiveLink()
  if (term) {
    const phrase = term.replace(/[?!]/g,'').trim().replace(/\s+/g,' ')
    const words = phrase.split(/\s+/).filter(w=>!['how','do','i','to','the','a','an','my'].includes(w))
    if (!words.length) words.push(term)
    const ranked = sections.map(s => {
      const fields = [s.text,s.keywords,s.body,s.title].map(t=>t.toLowerCase())
      const scores = words.map(w => {
        let best = 0
        fields.forEach((value,i) => {
          if (!value.includes(w)) return
          const exact = value.split(/[^a-z0-9]+/).includes(w)
          best = Math.max(best, exact ? [8, s.text===s.title ? 4 : 7, 3, 1][i] : 0.5)
        })
        return best
      })
      const route = queries[s.id]?.includes(phrase)
      const tool = fields[1].includes(words.join(' ')) && words.length > 1
      const hits = scores.filter(n=>n>0).length
      return {...s, complete: route || hits===words.length, hits,
        score: scores.reduce((a,b)=>a+b,0) + (route ? 1000 : 0) + (tool ? 6 : 0)}
    }).sort((a,b)=>b.score-a.score)
    const matches = ranked.filter(s=>s.complete)
    const suggestions = matches.length ? matches : ranked.filter(s=>s.hits && s.score>=3).slice(0,4)
    $('#results p').textContent = matches.length ? matches.length+' matching section'+(matches.length===1?'':'s') : suggestions.length ? 'No exact matches. Related topics' : 'No matches. Try “trim”, “volume” or “MP4”, or choose a topic from the menu.'
    $('#results aside').hidden = matches.length > 0
    $('#results div').replaceChildren(...suggestions.map(s=>{
      const a = document.createElement('a')
      a.href = '#'+s.id
      a.textContent = s.text
      const info = document.createElement('small')
      info.textContent = s.title === s.text ? s.body : s.title
      a.append(info)
      return a
    }))
  }
  if (!term && target?.matches('article h2')) {
    target.tabIndex = -1
    target.focus({preventScroll:true})
    target.scrollIntoView()
  }
  else window.scrollTo(0,0)
}
function navigate() {
  search.value = history.state?.guideQuery || ''
  $('main').focus({preventScroll:true})
  render()
}
window.onhashchange = navigate
window.onpopstate = navigate
document.addEventListener('click',event=>{
  const link = event.target.closest('a')
  if (link && !event.metaKey && !event.ctrlKey && link.hash && search.value.trim()) {
    event.preventDefault()
    history.replaceState({guideQuery:search.value}, '')
    history.pushState(null, '', link.hash)
    navigate()
  } else if (link && link.hash === location.hash) { event.preventDefault(); navigate() }
  if (!event.target.closest('nav,#menu')) toggleMenu(false)
})
search.oninput = () => {
  if (history.state?.guideQuery) history.replaceState(null, '')
  render()
}
document.onkeydown = event=>{
  if (dialog.open || event.metaKey || event.ctrlKey || event.altKey) return
  if (event.key === '/' && event.target!==search) {event.preventDefault(); search.focus(); search.select()}
  if (event.key === 'Escape') {
    history.replaceState(null, '')
    navigate()
  }
  if (event.key === 'Enter' && event.target===search && search.value.trim()) $('#results div a')?.click()
}
const canvas = $('.canvas')
function setScale(full) {
  canvas.classList.toggle('full',full)
  $('#size').textContent = full ? 'Fit image' : 'Actual size'
  canvas.scrollTo(0,0)
}
function setMarkers(visible) {
  canvas.classList.toggle('plain',!visible)
  $('#marks').textContent = visible ? 'Hide markers' : 'Show markers'
  $('.key').hidden = !visible
}
for (const button of document.querySelectorAll('.zoom')) button.onclick = () => {
  const photo = button.querySelector('.photo').cloneNode(true)
  photo.querySelector('img').loading = 'eager'
  const legend = button.parentElement.querySelector('.legend')
  canvas.replaceChildren(photo)
  $('.key').replaceChildren(...(legend ? [legend.cloneNode(true)] : []))
  $('#marks').hidden = !legend
  setMarkers(true)
  setScale(false)
  dialog.showModal()
  dialog.scrollTo(0,0)
}
$('#close').onclick = () => dialog.close()
$('#marks').onclick = () => setMarkers(canvas.classList.contains('plain'))
$('#size').onclick = () => setScale(!canvas.classList.contains('full'))
canvas.onclick = () => $('#size').click()
const stageTools = $('#stage-tools')
const stages = [...document.querySelectorAll('.workflow button')]
for (const stage of stages) stage.onclick = () => {
  const opening = stage.getAttribute('aria-expanded') !== 'true'
  for (const other of stages) other.setAttribute('aria-expanded', String(opening && other === stage))
  stageTools.hidden = !opening
  stageTools.replaceChildren()
  if (opening) for (const id of stage.dataset.pages.split(' ')) {
    const link = document.createElement('a')
    link.href = '#' + id
    link.textContent = document.getElementById(id).querySelector('h1')?.textContent || document.getElementById(id).textContent
    stageTools.append(link)
  }
}
render()
