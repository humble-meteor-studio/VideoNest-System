"""Generate one offline file. Run with --check to verify the committed copy."""
import re
import sys
import struct
from base64 import b64encode
from html import escape, unescape
from pathlib import Path
from topics import groups, shots, related, beginner, advanced, pins

root = Path(__file__).resolve().parent
def png(path):
    return 'data:image/png;base64,' + b64encode(path.read_bytes()).decode()

nav = '<a href="#home"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M3 3h7v7H3zM14 3h7v7h-7zM3 14h7v7H3zM14 14h7v7h-7z"/></svg>Overview</a>'
nav += ('<button type="button" id="toggle-groups"><svg aria-hidden="true" viewBox="0 0 24 24">'
        '<path d="M6 9l6-6 6 6M6 15l6 6 6-6"/></svg><span>Expand all</span></button>')
page_icon = '<svg aria-hidden="true" viewBox="0 0 24 24"><path d="M5 2h9l5 5v15H5zM14 2v6h5M9 12h6m-6 4h6"/></svg>'
pages = cards = ''
images = {}
titles = {key: title for group in groups.values() for key,title,_,_ in group}
if set(titles) != set(related) or set(titles) != set(shots):
    raise ValueError('Check topic, related guide and screenshot registrations')

for group, topics in groups.items():
    nav += (f'<details><summary>{group}'
            '<svg aria-hidden="true" viewBox="0 0 24 24"><path d="M9 5l7 7-7 7"/></svg>'
            '</summary>')
    cards += f'<h2>{group}</h2><div class="tasks">'
    for key, title, hint, tags in topics:
        nav += f'<a href="#{key}">{page_icon}{title}</a>'
        level = 'Beginner' if key in beginner else 'Advanced' if key in advanced else 'Intermediate'
        badge = f'<span class="level">{level}</span>'
        cards += f'<a href="#{key}" data-level="{level}"><span>{title}<small>{hint}</small>{badge}</span>›</a>'
        body = (root / f'{key}.html').read_text().strip()
        intro, *tasks = re.split('(?=<h2>)', body)
        toc = ''
        for i, task in enumerate(tasks):
            heading = task.split('</h2>')[0][4:]
            slug = re.sub('[^a-z0-9]+','-',unescape(heading).lower()).strip('-')
            anchor = key + '-' + slug
            toc += f'<a href="#{anchor}">{heading}</a>'
            tasks[i] = task.replace('<h2>',f'<h2 id="{anchor}">',1)
        for pos, name, caption in shots[key]:
            if name not in images:
                images[name] = png(root/'images'/(name+'.png'))
                source = f'id="img-{name}" src="{images[name]}"'
            else:
                source = f'data-copy="img-{name}"'
            with (root/'images'/(name+'.png')).open('rb') as image:
                width, height = struct.unpack('>II',image.read(24)[16:])
            build = 58 if name.startswith(('AG','Quick','Shelf')) else 59
            markers, labels = '', ''
            for number, (x, y, direction, label) in enumerate(pins.get(name, []), 1):
                markers += (f'<span aria-hidden="true" class="pin {direction}" '
                            f'style="left:{x}%;top:{y}%">{number}</span>')
                labels += f'<li><b>{number}</b>{escape(label)}</li>'
            legend = f'<ul class="legend">{labels}</ul>' if labels else ''
            tasks[pos-1] += (f'<figure><button class="zoom" aria-label="Enlarge image. {escape(caption)}">'
                f'<span class="photo" style="--ratio:{width/height:.6f}">'
                f'<img width="{width}" height="{height}" loading="lazy" alt="{escape(caption)}" {source}>'
                f'{markers}</span></button><figcaption>{escape(caption)}{legend}'
                f'<small>Build {build} · Click to enlarge</small></figcaption></figure>')
        links = ''.join(f'<a href="#{other}">{titles[other]} →</a>' for other in related[key])
        pages += (f'<article id="{key}" data-level="{level}" data-tags="{tags}" hidden><h1>{title}</h1>{intro}'
                  f'<div class="toc"><strong>On this page</strong>{toc}</div>{"".join(tasks)}'
                  f'<aside class="related"><strong>Related guides</strong>{links}</aside></article>')
    nav += '</details>'
    cards += '</div>'

html = (root/'template.html').read_text()
for name, value in dict(nav=nav, cards=cards, pages=pages, logo=png(root/'AppIcon.png'),
                        css=(root/'guide.css').read_text(), js=(root/'guide.js').read_text()).items():
    html = html.replace('{{'+name+'}}', value)
ids = re.findall(r' id="([^"]+)"',html)
if len(ids) != len(set(ids)):
    raise ValueError('Duplicate anchor')
for dest in re.findall(r'href="#([^"]+)"',html):
    if dest not in ids:
        raise ValueError(dest)
if set(images) != {p.stem for p in (root/'images').glob('*.png')}:
    raise ValueError('Unused screenshot')
if pins.keys() - images.keys():
    raise ValueError('Unknown image in annotation list')
output = root/'index.html'
if '--check' in sys.argv:
    if output.read_text() != html:
        sys.exit('Rebuild with python3 Manual/build.py')
else:
    output.write_text(html)
print(len(shots),'articles,',pages.count('<h2 '),'sections,',len(images),'screenshots')
