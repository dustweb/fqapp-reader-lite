(function () {
  'use strict';
  if (window.__fqEpub) return;
  let options = {}, identity = {}, entries = [], media = [], sourceLength = 0;
  let layoutRevision = 0, generation = 0, busy = true, savedOffset = 0;
  let pages = 1, page = 0, width = 1, height = 1, requestId = null;
  let style, paint, original = new Map(), ranges = [], scrollTimer, reflowTimer;
  let layoutSignature = '', clickTimer, userGesture = false, gestureTimer;
  let baseEntries = [], titleMetadata = {}, titleRestore = null;
  let clipTop = 0, clipBottom = Infinity, windowController = null;
  let projectionFonts = new Map(), backPaint = null, paintBodyStyle = null;
  let bubbleMetadata = [], bubbleRestore = [];
  const paintImages = new Map();
  const publisherViewportStyles = new Map(), publisherViewportMedia = new Map();
  let pointerDown = false, downX = 0, downY = 0, downAt = 0, moved = false, suppressClick = false;
  let downWindowScroll = null;
  let lastTapAt = 0, lastTapX = 0, lastTapY = 0, applyTimer;
  const byText = new Map();
  const raf = () => new Promise(resolve => requestAnimationFrame(resolve));
  const number = (value, fallback) => Number.isFinite(Number(value)) ? Number(value) : fallback;
  const clamp = (value, low, high) => Math.max(low, Math.min(high, value));
  function send(value) {
    const event = Object.assign({}, identity, { layoutRevision }, value);
    try {
      if (options.embedded && parent !== window && parent.__fqEpubWindow) parent.__fqEpubWindow.childEvent(event, window);
      else FqReader.event(JSON.stringify(event));
    } catch (_) {}
    return event;
  }
  function fail(code, message, id) { send({ type: 'error', code, message: String(message), requestId: id || requestId }); }
  function elementMap() {
    const result = new Map();
    document.querySelectorAll('[data-fq-epub-node]').forEach(el => result.set(el.getAttribute('data-fq-epub-node'), el));
    return result;
  }
  function bind(projection) {
    const elements = elementMap();
    entries = []; media = []; byText.clear();
    sourceLength = Math.max(0, number(projection.sourceLength, 0));
    for (const item of projection.nodes || []) {
      const el = elements.get(String(item.element));
      const texts = el ? Array.from(el.childNodes).filter(node => node.nodeType === Node.TEXT_NODE) : [];
      const node = texts[number(item.ordinal, 0)];
      if (!node || (node.data !== item.text && node.data !== item.original)) throw new Error('正文投影节点不匹配: ' + item.element + '/' + item.ordinal);
      if (node.data !== item.text) node.data = item.text;
      const mapped = [];
      for (const run of item.runs || []) {
        const [a, b, from, to, linear] = run.map(Number);
        if (![a,b,from,to,linear].every(Number.isFinite) || a < 0 || b < a || b > node.length || from < 0 || to < from || to > sourceLength || (linear === 1 && b - a !== to - from)) throw new Error('正文投影范围无效');
        mapped.push({ a, b, from, to, linear: linear === 1 });
      }
      const entry = { node, runs: mapped, styles: item.styles || [], wrapper: null };
      entries.push(entry); byText.set(node, entry);
    }
    for (const item of projection.media || []) {
      const el = elements.get(String(item.element));
      if (el) media.push({ el, from: clamp(number(item.start, 0), 0, sourceLength), to: clamp(number(item.end, item.start), 0, sourceLength) });
    }
    baseEntries = entries.slice(); titleMetadata = projection.title || {};bubbleMetadata=projection.bubbles||[];
    projectionFonts.clear();
    const collect = value => { if(value&&value['font-src']&&value['font-family'])projectionFonts.set(String(value['font-family']),String(value['font-src'])); };
    for(const item of projection.nodes||[])for(const value of item.styles||[])collect(value.style);
    for(const piece of titleMetadata.pieces||[]){collect(piece.style);for(const value of piece.styles||[])collect(value.style);}
  }
  // Android WebView before Chromium 86 lacks Element.replaceChildren().
  // Preserve the original nodes so source projections survive style changes.
  function resetChildren(element, children) {
    element.textContent = '';
    if (children) element.append(...children);
  }
  function restoreProjectedStyles() {
    for(const value of bubbleRestore.reverse())value.wrapper.replaceWith(value.node);bubbleRestore=[];
    if (titleRestore) { resetChildren(titleRestore.element, titleRestore.children); titleRestore = null; }
    for (const entry of baseEntries) if (entry.wrapper) { entry.wrapper.replaceWith(entry.node); entry.wrapper = null; }
    entries = baseEntries.slice(); byText.clear(); entries.forEach(entry => byText.set(entry.node, entry));
  }
  function slicedRuns(runs, start, end, textLength) {
    const result = [];
    for (const run of runs) {
      if (run.a === run.b) {
        if (run.a >= start && (run.a < end || end === textLength && run.a === end)) result.push({ a: run.a-start, b: run.b-start, from: run.from, to: run.to, linear: false });
        continue;
      }
      const a = Math.max(start, run.a), b = Math.min(end, run.b);
      if (b > a) result.push({ a: a-start, b: b-start, from: run.linear ? run.from+a-run.a : run.from, to: run.linear ? run.from+b-run.a : run.to, linear: run.linear });
    }
    return result;
  }
  function appendStyledText(parent, text, runs, styles) {
    const bounds = Array.from(new Set([0,text.length,...styles.flatMap(value => [clamp(value.start,0,text.length),clamp(value.end,0,text.length)])])).sort((a,b)=>a-b);
    if (text.length === 0) bounds.push(0);
    const result = [];
    for (let i=0;i+1<bounds.length;i++) {
      const start=bounds[i], end=bounds[i+1], span=document.createElement('span'), node=document.createTextNode(text.slice(start,end));
      for (const value of styles) if (value.start < end && value.end > start) for (const [key,css] of Object.entries(value.style || {})) if(key!=='font-src')span.style.setProperty(key,String(css),'important');
      span.appendChild(node); parent.appendChild(span); result.push({node,runs:slicedRuns(runs,start,end,text.length)});
    }
    return result;
  }
  function applyProjectedStyles() {
    const f=options.features||{}, publisher=f.publisher===true, off=key=>!publisher||f[key]===false;
    const allow=key=>!publisher||(key==='font-size'?off('size'):/^font/.test(key)?off('font'):/decoration|shadow|background|border/.test(key)?off('decoration'):/color/.test(key)?off('color'):off('paragraph'));
    const next=[];
    for (const entry of baseEntries) {
      const styles=entry.styles.map(value=>({start:number(value.start,0),end:number(value.end,0),style:Object.fromEntries(Object.entries(value.style||{}).filter(([key])=>allow(key)))})).filter(value=>Object.keys(value.style).length);
      if (!styles.length) {next.push(entry);continue;}
      const wrapper=document.createElement('span');entry.node.replaceWith(wrapper);entry.wrapper=wrapper;
      next.push(...appendStyledText(wrapper,entry.node.data,entry.runs,styles));
    }
    entries=next;
    if (off('title') && titleMetadata.element) {
      const element=elementMap().get(String(titleMetadata.element));
      if (element && element!==document.body) {
        element.style.setProperty('font-family',options.titleFontPath?'fq-reader-title':options.fontPath?'fq-reader-body':options.fontFamily||'sans-serif','important');
        element.style.setProperty('font-size',`${number(options.titleSize,options.fontSize||20)}px`,'important');
        element.style.setProperty('letter-spacing',`${number(options.titleLetterSpacing,0)}px`,'important');
        element.style.setProperty('font-weight',String(number(options.titleWeight,600)),'important');
        element.style.setProperty('color',options.titleColor||options.color||'#222','important');
        element.style.setProperty('line-height',String(number(options.titleLineHeight,options.lineHeight||1.5)),'important');
        element.style.setProperty('text-align',options.titleAlign||'start','important');
        element.style.setProperty('text-indent','0','important');
        element.style.setProperty('margin-top',`${number(options.titleTop,0)}px`,'important');
        element.style.setProperty('margin-bottom',`${number(options.titleBottom,0)}px`,'important');
        if (options.titleHidden || titleMetadata.hidden) element.style.setProperty('display','none','important');
        if (Array.isArray(titleMetadata.pieces) && titleMetadata.pieces.length) {
          const removed=new Set(entries.filter(entry=>element.contains(entry.node)));
          entries=entries.filter(entry=>!removed.has(entry));
          titleRestore={element,children:Array.from(element.childNodes)};resetChildren(element);
          for (const [index,piece] of titleMetadata.pieces.entries()) {
            const part=document.createElement('span'), text=String(piece.text||''), from=number(piece.start,0), to=number(piece.end,from);
            for (const [key,value] of Object.entries(piece.style||{})) if(key!=='font-src')part.style.setProperty(key,String(value),'important');
            part.style.setProperty('font-size',`${number(piece.scale,1)}em`,'important');
            part.style.setProperty('display','block','important');
            part.style.setProperty('margin-top',`${index?number(piece.gapBefore,0):0}px`,'important');
            part.style.setProperty('margin-bottom','0','important');
            element.appendChild(part);
            entries.push(...appendStyledText(part,text,[{a:0,b:text.length,from,to,linear:text.length===to-from}],piece.styles||[]));
          }
        }
      }
    }
    byText.clear();entries.forEach(entry=>byText.set(entry.node,entry));
  }
  function applyBubbles() {
    for(const item of bubbleMetadata){
      const point=pointForSource(number(item.end,item.start),'end');if(!point)throw new Error('段评气泡缺少可验证的正文投影');
      const entry=byText.get(point[0]);if(!entry)throw new Error('段评气泡正文节点已变化');
      const wrapper=document.createElement('span'),bubble=document.createElement('span'),mask=document.createElement('span'),label=document.createElement('span');
      bubble.setAttribute('data-fq-reader-bubble',String(item.paraIndex));bubble.__fqBubble=item;
      const set=(el,key,value)=>el.style.setProperty(key,String(value),'important');
      for(const el of [bubble,mask,label]){el.setAttribute('data-fq-reader-runtime','bubble');set(el,'user-select','none');set(el,'-webkit-user-select','none');}
      for(const [key,value] of Object.entries({display:'inline-block',position:'relative',width:number(item.width,24)+'px',height:number(item.height,24)+'px','margin-left':number(item.gap,8)+'px','vertical-align':'middle','text-indent':'0','white-space':'nowrap',cursor:'pointer','font-size':number(item.textSize,8)+'px','line-height':number(item.height,24)+'px','letter-spacing':'0','font-family':'sans-serif','font-style':'normal','font-weight':'400','text-align':'center',color:item.color||options.color||'#222'}))set(bubble,key,value);
      for(const key of ['left','right','top','bottom'])set(mask,key,'0');set(mask,'position','absolute');set(mask,'background-color',item.color||options.color||'#222');
      set(mask,'-webkit-mask-image',`url(${JSON.stringify(item.asset||'')})`);set(mask,'-webkit-mask-size','100% 100%');set(mask,'-webkit-mask-repeat','no-repeat');
      set(label,'position','relative');label.textContent=String(item.label===undefined?item.count||0:item.label);bubble.append(mask,label);
      const local=point[1],left=document.createTextNode(entry.node.data.slice(0,local)),right=document.createTextNode(entry.node.data.slice(local));
      wrapper.append(left,bubble,right);entry.node.replaceWith(wrapper);bubbleRestore.push({wrapper,node:entry.node});
      const replacement=[{node:left,runs:slicedRuns(entry.runs,0,local,entry.node.length)},{node:right,runs:slicedRuns(entry.runs,local,entry.node.length,entry.node.length)}];
      const index=entries.indexOf(entry);entries.splice(index,1,...replacement);byText.delete(entry.node);for(const value of replacement)byText.set(value.node,value);
    }
  }
  function toSource(entry, offset, bias) {
    let nearest = null, distance = Infinity;
    const anchor = entry.runs.find(run => run.a === run.b && run.a === offset);
    if (anchor) return bias === 'end' ? anchor.to : anchor.from;
    for (let index = 0; index < entry.runs.length; index++) {
      const run = entry.runs[index];
      if (offset >= run.a && offset <= run.b) {
        if (run.a === run.b) return bias === 'end' ? run.to : run.from;
        if (bias !== 'end' && offset === run.b && entry.runs[index + 1] && entry.runs[index + 1].a === offset) continue;
        if (offset === run.a) return run.from;
        if (offset === run.b) return run.to;
        return run.linear ? run.from + offset - run.a : bias === 'end' ? run.to : run.from;
      }
      const d = Math.min(Math.abs(offset - run.a), Math.abs(offset - run.b));
      if (d < distance) { distance = d; nearest = offset < run.a ? run.from : run.to; }
    }
    return nearest;
  }
  function containsSource(run, offset, bias) {
    return run.from === run.to ? offset === run.from : bias === 'end'
      ? offset > run.from && offset <= run.to : offset >= run.from && offset < run.to;
  }
  function pointForSource(offset, bias) {
    offset = clamp(number(offset, 0), 0, sourceLength);
    let nearest = null, distance = Infinity;
    const candidates = [];
    for (const entry of entries) for (const run of entry.runs) {
      if (offset >= run.from && offset <= run.to) {
        const local = run.linear ? run.a + offset - run.from : offset === run.to || bias === 'end' ? run.b : run.a;
        candidates.push({ node: entry.node, local: clamp(local, run.a, run.b), run });
      }
      const d = Math.min(Math.abs(offset - run.from), Math.abs(offset - run.to));
      if (d < distance) { distance = d; nearest = [entry.node, offset < run.from ? run.a : run.b, run.a === run.b]; }
    }
    if (candidates.length) {
      const directional = candidates.filter(value => containsSource(value.run, offset, bias));
      const text = candidates.filter(value => value.run.a < value.run.b);
      const choose = values => bias === 'end' ? values[values.length - 1] : values[0];
      const chosen = choose(text.filter(value => containsSource(value.run, offset, bias)))
        || (offset === sourceLength ? text[text.length - 1] : null) || choose(directional) || choose(text) || choose(candidates);
      return [chosen.node, chosen.local, chosen.run.a === chosen.run.b];
    }
    return nearest;
  }
  function nodeRange(node, start, end) {
    const result = document.createRange(); result.setStart(node, clamp(start, 0, node.length)); result.setEnd(node, clamp(end, start, node.length)); return result;
  }
  function pointRects(node, offset) {
    const range=nodeRange(node,offset,offset), boxes=Array.from(range.getClientRects()).filter(rect=>rect.height>.1);
    if (boxes.length) return boxes.map(rect=>new DOMRect(rect.left,rect.top,Math.max(1,rect.width),rect.height));
    const parent=node.parentElement;if(!parent)return [];
    const rect=parent.getBoundingClientRect(), computed=getComputedStyle(parent);
    if(computed.display==='none'||computed.visibility==='hidden')return [];
    return [new DOMRect(rect.left,rect.top,1,Math.max(1,parseFloat(computed.lineHeight)||parseFloat(computed.fontSize)||16))];
  }
  function usable(rect) { return rect && rect.width > .1 && rect.height > .1; }
  function viewportHeight() { return Math.max(1, options.embedded ? number(options.viewportHeight, parent.innerHeight) : innerHeight); }
  function visible(rect) { return usable(rect) && rect.right > 0 && rect.bottom > (options.embedded ? clipTop : 0) && rect.left < width && rect.top < (options.embedded ? clipBottom : height); }
  function rectJson(rect) { return { left: rect.left, top: rect.top, right: rect.right, bottom: rect.bottom, width: rect.width, height: rect.height }; }
  function rectsFor(start, end) {
    start = clamp(number(start, 0), 0, sourceLength); end = clamp(number(end, start), start, sourceLength);
    const result = [];
    if (start === end) {
      const exact = entries.some(entry => entry.runs.some(run => run.a < run.b && containsSource(run, start, 'start')));
      const image = media.find(item => containsSource(item, start, 'start'))
        || (start === sourceLength ? media.find(item => item.to === start) : null);
      if (!exact && image) { const rect = image.el.getBoundingClientRect(); return usable(rect) ? [rect] : []; }
      const point = pointForSource(start, 'start');
      if (point) {
        if (point[2] || point[0].length === 0) return pointRects(point[0],point[1]);
        const a = Math.min(point[1], Math.max(0, point[0].length - 1));
        return Array.from(nodeRange(point[0], a, Math.min(point[0].length, a + 1)).getClientRects()).filter(usable);
      }
      if (image) { const rect = image.el.getBoundingClientRect(); if (usable(rect)) result.push(rect); }
      return result;
    }
    for (const entry of entries) for (const run of entry.runs) {
      if (end === start ? start < run.from || start > run.to : end <= run.from || start >= run.to) continue;
      if (run.a === run.b) continue;
      let a = run.a, b = run.b;
      if (run.linear) { a += clamp(start - run.from, 0, run.b - run.a); b = run.a + clamp(end - run.from, 0, run.b - run.a); }
      if (a === b) { if (b < entry.node.length) b++; else if (a > 0) a--; }
      for (const rect of Array.from(nodeRange(entry.node, a, b).getClientRects())) if (usable(rect)) result.push(rect);
    }
    for (const item of media) if (end === start ? start === item.from : end > item.from && start <= item.to) {
      const rect = item.el.getBoundingClientRect(); if (usable(rect)) result.push(rect);
    }
    return result;
  }
  function union(rects) {
    if (!rects.length) return null;
    const left = Math.min(...rects.map(rect => rect.left)), top = Math.min(...rects.map(rect => rect.top));
    const right = Math.max(...rects.map(rect => rect.right)), bottom = Math.max(...rects.map(rect => rect.bottom));
    return { left, top, right, bottom, width: right - left, height: bottom - top };
  }
  // Index the rects already read on the first pass. Include partially visible
  // neighbours (fractional scroll, two columns, last page clamped to maxScroll).
  // Long runs stay in a shared list so memory is bounded by the node count.
  // Publisher positioning and continuous scrolling still use live geometry.
  let pageEntries = null, movingPage = false, deferredMove = null;
  function indexEntry(index, entry, boxes) {
    let left = Infinity, right = -Infinity;
    for (const box of boxes) if (usable(box)) {
      left = Math.min(left, box.left);
      right = Math.max(right, box.right);
    }
    if (left === Infinity) return;
    const first = Math.max(0, Math.floor((left + pageX()) / width) - 1);
    const last = Math.min(pages - 1, Math.floor((right + pageX()) / width) + 1);
    if (last - first > 6) { index.shared.push(entry); return; }
    for (let i = first; i <= last; i++) {
      if (!index.byPage.has(i)) index.byPage.set(i, []);
      index.byPage.get(i).push(entry);
    }
  }
  function visibleBounds() {
    let first = null, last = null;
    // With an odd column count the last spread is clamped to maxScroll.
    // Its left column belongs to the preceding spread. A resume anchor
    // taken there would turn a style change or a reopen into a reverse turn.
    const overlap = options.paged && number(options.columns, 1) === 2 && page === pages - 1
      ? Math.max(0, page * width - pageX()) : 0;
    const onPage = overlap ? rect => visible(rect) && rect.right > overlap : visible;
    const canIndex = options.paged && !options.embedded && entries.length >= 64 &&
      !(options.features && options.features.publisher) && !busy;
    const key = canIndex ? signature() : null;
    const cached = canIndex && pageEntries && pageEntries.key === key;
    const building = canIndex && !cached ? {key, byPage:new Map(), shared:[]} : null;
    const candidates = cached ? (pageEntries.byPage.get(page) || []).concat(pageEntries.shared) : entries;
    for (const entry of candidates) {
      const boxes = entry.node.length ? Array.from(nodeRange(entry.node, 0, entry.node.length).getClientRects()) : pointRects(entry.node,0);
      if (building) indexEntry(building, entry, boxes);
      if (!boxes.some(onPage)) continue;
      for (const run of entry.runs) {
        if (run.a === run.b) { if(pointRects(entry.node,run.a).some(onPage)){first=first===null?run.from:Math.min(first,run.from);last=last===null?run.to:Math.max(last,run.to);}continue; }
        if (!Array.from(nodeRange(entry.node, run.a, run.b).getClientRects()).some(onPage)) continue;
        let low = run.a, high = run.b;
        while (low < high) {
          const mid = Math.floor((low + high) / 2), rect = nodeRange(entry.node, mid, Math.min(entry.node.length, mid + 1)).getBoundingClientRect();
          if (options.paged ? rect.right <= overlap : rect.bottom <= (options.embedded ? clipTop : 0)) low = mid + 1; else high = mid;
        }
        const from = toSource(entry, low, 'start');
        low = run.a; high = run.b;
        while (low < high) {
          const mid = Math.floor((low + high) / 2), rect = nodeRange(entry.node, mid, Math.min(entry.node.length, mid + 1)).getBoundingClientRect();
          if (options.paged ? rect.left < width : rect.top < (options.embedded ? clipBottom : height)) low = mid + 1; else high = mid;
        }
        const to = toSource(entry, low, 'end');
        if (from !== null) first = first === null ? from : Math.min(first, from);
        if (to !== null) last = last === null ? to : Math.max(last, to);
      }
    }
    if (building) pageEntries = building;
    for (const item of media) if (onPage(item.el.getBoundingClientRect())) {
      first = first === null ? item.from : Math.min(first, item.from); last = last === null ? item.to : Math.max(last, item.to);
    }
    return [first === null ? savedOffset : first, last === null ? savedOffset : last];
  }
  // Keep the Android WebView's root viewport stationary. Its native scroll
  // position can be replayed independently of the JS/bitmap commit. Only the
  // inner column scroller owns the current page, including during a reflow.
  function pageX() { return options.paged ? document.body.scrollLeft : 0; }
  function scrollReaderTo(x, y) {
    if (options.paged) document.body.scrollLeft = x;
    else window.scrollTo(0, y);
  }
  function dimensions() {
    width = Math.max(1, innerWidth); height = viewportHeight();
    const scrolling = options.paged ? document.body : document.scrollingElement || document.documentElement;
    const maxScroll = Math.max(0, options.embedded ? contentHeight() - height : options.paged ? scrolling.scrollWidth - width : scrolling.scrollHeight - height);
    pages = Math.max(1, Math.ceil((maxScroll - .5) / (options.paged ? width : height)) + 1);
    const scrollPos = options.embedded ? clipTop : options.paged ? pageX() : scrollY;
    // An odd last column in two-column mode can stop half a screen early.
    const atEnd = maxScroll > 0 && scrollPos >= maxScroll - 1;
    page = clamp(atEnd ? pages - 1 : options.paged ? Math.round(scrollPos / width) : Math.floor(scrollPos / height), 0, pages - 1);
    return maxScroll;
  }
  function contentHeight() {
    const body = document.body, box = body.getBoundingClientRect();
    return Math.ceil(Math.max(1, body.scrollHeight, box.height + Math.max(0, box.top)));
  }
  function releasePaintBody() {
    if(!paintBodyStyle)return;
    for(const [key,value] of Object.entries(paintBodyStyle)){
      if(value.value)document.body.style.setProperty(key,value.value,value.priority);else document.body.style.removeProperty(key);
    }
    paintBodyStyle=null;
  }
  function backgroundContext() {
    if(!backPaint){backPaint=document.createElement('canvas');backPaint.setAttribute('data-fq-reader-runtime','paint');backPaint.setAttribute('aria-hidden','true');document.body.appendChild(backPaint);}
    if(!paintBodyStyle){
      paintBodyStyle={};for(const key of ['position','isolation'])paintBodyStyle[key]={value:document.body.style.getPropertyValue(key),priority:document.body.style.getPropertyPriority(key)};
      if(getComputedStyle(document.body).position==='static')document.body.style.setProperty('position','relative','important');
      document.body.style.setProperty('isolation','isolate','important');
    }
    const top=options.embedded?clipTop:0,bottom=options.embedded?Math.min(clipBottom,contentHeight()):height,body=document.body.getBoundingClientRect(),ratio=Math.min(2,devicePixelRatio||1);
    const h=Math.max(1,bottom-top);
    Object.assign(backPaint.style,{position:'absolute',pointerEvents:'none',zIndex:'-1',left:(pageX()-body.left-document.body.clientLeft)+'px',top:(top-body.top-document.body.clientTop)+'px',width:width+'px',height:h+'px'});
    backPaint.width=Math.ceil(width*ratio);backPaint.height=Math.ceil(h*ratio);
    const canvas=backPaint.getContext('2d');canvas.scale(ratio,ratio);canvas.translate(0,-top);return canvas;
  }
  function decorationImage(url) {
    if(paintImages.has(url))return paintImages.get(url);
    const image=new Image();paintImages.set(url,image);
    image.onload=()=>{if(!busy)renderPaint();};
    image.onerror=()=>{paintImages.set(url,null);fail('DECORATION_ASSET_FAILED','规则背景图片无法加载: '+url);};
    image.src=url;return image;
  }
  function drawBackground(canvas,rect,item) {
    if(item.backgroundColor){canvas.fillStyle=item.backgroundColor;canvas.fillRect(rect.left,rect.top,rect.width,rect.height);}
    if(!item.backgroundImage)return;
    const image=decorationImage(item.backgroundImage);if(!image||!image.complete||!image.naturalWidth||!image.naturalHeight)return;
    const scale=clamp(number(item.imageScale,1),.1,5),w=rect.width*scale,h=rect.height*scale,x=rect.left+(rect.width-w)/2,y=rect.top+(rect.height-h)/2;
    canvas.save();canvas.beginPath();canvas.rect(rect.left,rect.top,rect.width,rect.height);canvas.clip();
    const iw=image.naturalWidth,ih=image.naturalHeight,fit=number(item.imageFit,2);
    if(fit===0){
      const tw=Math.max(1,number(item.imageWidth,iw)*scale),th=Math.max(1,number(item.imageHeight,ih)*scale);
      for(let dy=rect.top;dy<rect.bottom;dy+=th)for(let dx=rect.left;dx<rect.right;dx+=tw)canvas.drawImage(image,dx,dy,tw,th);
    }else if(fit===1)canvas.drawImage(image,x,y,w,h);
    else if(fit===3){
      const p=item.ninePatch||{},sx=[0,iw*clamp(number(p.left,.1),0,.49),iw*(1-clamp(number(p.right,.1),0,.49)),iw],sy=[0,ih*clamp(number(p.top,.1),0,.49),ih*(1-clamp(number(p.bottom,.1),0,.49)),ih];
      const kx=Math.min(1,w/Math.max(1,sx[1]+iw-sx[2])),ky=Math.min(1,h/Math.max(1,sy[1]+ih-sy[2]));
      const dx=[x,x+sx[1]*kx,x+w-(iw-sx[2])*kx,x+w],dy=[y,y+sy[1]*ky,y+h-(ih-sy[2])*ky,y+h];
      for(let row=0;row<3;row++)for(let col=0;col<3;col++)if(sx[col+1]>sx[col]&&sy[row+1]>sy[row]&&dx[col+1]>dx[col]&&dy[row+1]>dy[row])canvas.drawImage(image,sx[col],sy[row],sx[col+1]-sx[col],sy[row+1]-sy[row],dx[col],dy[row],dx[col+1]-dx[col],dy[row+1]-dy[row]);
    }else{
      const cover=Math.max(w/iw,h/ih),sw=w/cover,sh=h/cover;canvas.drawImage(image,(iw-sw)/2,(ih-sh)/2,sw,sh,x,y,w,h);
    }
    canvas.restore();
  }
  function visualLines(rects) {
    const groups=[];
    for(const rect of rects.slice().sort((a,b)=>a.top-b.top||a.left-b.left)){
      const columns=options.paged&&number(options.columns,1)===2?2:1,colWidth=(width-number(options.paddingLeft,0)-number(options.paddingRight,0))/columns;
      const column=columns===1?0:clamp(Math.floor((rect.left-number(options.paddingLeft,0))/Math.max(1,colWidth)),0,columns-1);
      const line=groups.find(value=>value.column===column&&Math.abs((value.top+value.bottom)/2-(rect.top+rect.bottom)/2)<Math.max(value.height,rect.height)*.45);
      if(line){line.left=Math.min(line.left,rect.left);line.right=Math.max(line.right,rect.right);line.top=Math.min(line.top,rect.top);line.bottom=Math.max(line.bottom,rect.bottom);line.height=line.bottom-line.top;line.width=line.right-line.left;}
      else groups.push(Object.assign(rectJson(rect),{column}));
    }
    return groups;
  }
  function drawUnderline(rect,item,mode) {
    if(rect.right<=rect.left)return;
    const svg=document.createElementNS('http://www.w3.org/2000/svg','svg'),y=rect.bottom+number(item.offset,0),path=document.createElementNS(svg.namespaceURI,'path');
    Object.assign(svg.style,{position:'absolute',pointerEvents:'none',left:rect.left+'px',top:(y-50)+'px',width:(rect.right-rect.left)+'px',height:'100px',overflow:'visible'});
    svg.setAttribute('viewBox',`0 0 ${rect.right-rect.left} 100`);
    const w=rect.right-rect.left;
    if(mode===5&&item.svgPath){path.setAttribute('d',item.svgPath);path.setAttribute('transform',`scale(${w/100},1)`);}
    else if(mode===3){
      let d='M0 50',up=true;for(let x=0;x<w;x+=Math.max(1,number(item.waveStep,6))){const end=Math.min(w,x+Math.max(1,number(item.waveStep,6)));d+=` Q${(x+end)/2} ${50+(up?-1:1)*number(item.waveAmplitude,3)} ${end} 50`;up=!up;}path.setAttribute('d',d);
    }else path.setAttribute('d',`M0 50H${w}`+(mode===4?`M0 ${50+number(item.doubleGap,3)}H${w}`:''));
    path.setAttribute('fill','none');path.setAttribute('stroke',item.color||options.accentColor||'#7788aa');path.setAttribute('stroke-width',String(Math.max(.1,number(item.width,1.5))));path.setAttribute('vector-effect','non-scaling-stroke');
    if(mode===2||item.dashed)path.setAttribute('stroke-dasharray',`${Math.max(.1,number(item.dash,8))} ${Math.max(.1,number(item.gap,5))}`);
    svg.appendChild(path);paint.appendChild(svg);
  }
  function renderPaint() {
    if (!paint) return;
    resetChildren(paint);if(backPaint)backPaint.getContext('2d').clearRect(0,0,backPaint.width,backPaint.height);
    const resolved=ranges.map(item=>({item,rects:rectsFor(item.start,item.end).filter(visible)}));
    const hasBackground=resolved.some(value=>value.rects.length&&(value.item.backgroundColor||value.item.backgroundImage||!value.item.deletion&&!value.item.underline&&!['underline','readerUnderline','ruleDecoration'].includes(value.item.type)));
    const canvas=hasBackground?backgroundContext():null;
    if(!canvas&&backPaint){backPaint.remove();backPaint=null;releasePaintBody();}
    const blocked=resolved.filter(value=>value.item.type==='ruleDecoration'&&number(value.item.underlineMode,0)!==0).flatMap(value=>value.rects);
    for(const {item,rects} of resolved){
      if(item.deletion){
        for(const rect of rects.slice(0,1)){
          const mark=document.createElement('span');Object.assign(mark.style,{position:'absolute',pointerEvents:'none',left:rect.left+'px',top:rect.top+'px',width:'5px',height:Math.max(8,rect.height)+'px',borderLeft:`2px dashed ${item.color||'#bb5555'}`,borderTop:`2px solid ${item.color||'#bb5555'}`,boxSizing:'border-box'});paint.appendChild(mark);
        }
        continue;
      }
      if(canvas)for(const rect of rects){
        if(item.backgroundColor||item.backgroundImage)drawBackground(canvas,rect,item);
        else if(!item.underline&&!['underline','readerUnderline','ruleDecoration'].includes(item.type)){canvas.fillStyle=item.color||'rgba(120,150,220,.25)';canvas.fillRect(rect.left,rect.top,rect.width,rect.height);}
      }
      const mode=number(item.underlineMode,item.underline||item.type==='underline'?1:0);if(!mode)continue;
      for(const line of visualLines(rects)){
        let left=line.left,right=line.right;
        if(item.fullWidth){
          const count=options.paged&&number(options.columns,1)===2?2:1,gap=count===2?number(options.paddingLeft,0)+number(options.paddingRight,0):0,colWidth=(width-number(options.paddingLeft,0)-number(options.paddingRight,0)-gap)/count;
          left=number(options.paddingLeft,0)+line.column*(colWidth+gap);right=left+colWidth;
        }
        let segments=[[left,right]];
        if(item.subtractRuleUnderlines)for(const box of blocked.filter(box=>(box.top+box.bottom)/2>=line.top&&(box.top+box.bottom)/2<=line.bottom))segments=segments.flatMap(([a,b])=>box.right<=a||box.left>=b?[[a,b]]:[[a,Math.max(a,box.left)],[Math.min(b,box.right),b]]).filter(([a,b])=>b>a);
        for(const [a,b] of segments)drawUnderline(Object.assign({},line,{left:a,right:b,width:b-a}),item,mode);
      }
    }
  }
  function rememberVisibleOffset(bounds) {
    // Keep the requested character across reflows until navigation leaves that range.
    if (options.embedded || savedOffset < bounds[0] || savedOffset >= bounds[1]) savedOffset = bounds[0];
  }
  function report(type, moving, id) {
    if (busy) return null;
    const maxScroll = dimensions(), bounds = visibleBounds();
    rememberVisibleOffset(bounds);
    renderPaint();
    return send({ type: type || 'position', offset: savedOffset, endOffset: bounds[1], pageIndex: page, pageCount: pages, textLength: sourceLength, sourceLength, contentHeight: contentHeight(), scroll: options.embedded ? clipTop : options.paged ? pageX() : scrollY, maxScroll, viewportHeight: height, viewportWidth: width, moving: !!moving, requestId: id || null });
  }
  function go(offset) {
    dimensions();
    if (options.embedded) return;
    savedOffset = offset;
    if (offset < 0) { scrollReaderTo(options.paged ? (pages - 1) * width : 0, options.paged ? 0 : dimensions()); return; }
    const rects = rectsFor(offset, offset), rect = rects.find(usable);
    if (rect) {
      if (options.paged) scrollReaderTo(Math.max(0, Math.floor((rect.left + pageX() + .5) / width)) * width, 0);
      else scrollTo(0, Math.max(0, rect.top + scrollY - number(options.paddingTop, 0)));
    } else if (!entries.length && media.length) {
      const item = media.reduce((best, value) => Math.abs(value.from - offset) < Math.abs(best.from - offset) ? value : best, media[0]);
      const box = item.el.getBoundingClientRect();
      scrollReaderTo(options.paged ? Math.floor((box.left + pageX()) / width) * width : 0, options.paged ? 0 : Math.max(0, box.top + scrollY));
    } else if (offset === 0 || sourceLength === 0) scrollReaderTo(0, 0);
    else {
      const point = pointForSource(offset, 'start');
      if (!point) throw new Error('该源位置没有可验证的 DOM 投影');
      const box = nodeRange(point[0], Math.max(0, point[1] - (point[1] === point[0].length ? 1 : 0)), Math.min(point[0].length, point[1] + 1)).getBoundingClientRect();
      if (!usable(box)) throw new Error('该源位置当前不可见');
      scrollReaderTo(options.paged ? Math.floor((box.left + pageX()) / width) * width : 0, options.paged ? 0 : Math.max(0, box.top + scrollY - number(options.paddingTop, 0)));
    }
  }
  function readerStyles() {
    const o = options, f = o.features || {}, off = key => f.publisher !== true || f[key] === false;
    const overrideColor = off('color') || o.forceColor === true;
    releasePaintBody();
    restoreProjectedStyles();
    for (const [el, value] of original) if (el.isConnected) { if (value === null) el.removeAttribute('style'); else el.setAttribute('style', value); }
    const set = (el, key, value) => el.style.setProperty(key, String(value), 'important');
    const root = document.documentElement, body = document.body;
    const family = o.fontPath ? 'fq-reader-body' : o.fontFamily || 'sans-serif', titleFamily = o.titleFontPath ? 'fq-reader-title' : family;
    const bodyFontUrl = '/__reader_font/body?f=' + encodeURIComponent(o.fontPath || '');
    const titleFontUrl = '/__reader_font/title?f=' + encodeURIComponent(o.titleFontPath || '');
    let css = `@font-face{font-family:fq-reader-body;src:url(${JSON.stringify(bodyFontUrl)})}@font-face{font-family:fq-reader-title;src:url(${JSON.stringify(titleFontUrl)})}`;
    for(const [family,url] of projectionFonts)css+=`@font-face{font-family:${JSON.stringify(family)};src:url(${JSON.stringify(url)})}`;
    set(root, 'margin', 0); set(root, 'padding', 0); set(root, 'background-color', o.transparentBackground ? 'transparent' : o.background || 'transparent');
    set(body, 'box-sizing', 'border-box'); set(body, 'margin', 0);
    set(body, 'padding', `${number(o.paddingTop, 0)}px ${number(o.paddingRight, 0)}px ${number(o.paddingBottom, 0)}px ${number(o.paddingLeft, 0)}px`);
    set(body, 'min-height', `${viewportHeight()}px`); set(body, 'overflow-wrap', 'anywhere');
    if (off('font')) set(root, 'font-family', family);
    if (off('size')) set(root, 'font-size', `${number(o.fontSize, 20)}px`);
    if (overrideColor) set(root, 'color', o.color || '#222');
    else if (o.color) root.style.setProperty('color', String(o.color));
    if (off('paragraph')) set(root, 'line-height', number(o.lineHeight, 1.5));
    for (const el of [body, ...body.querySelectorAll('*')]) {
      // Older WebViews expose MathML as plain Elements without inline styles.
      if (!el.style || el.closest('[data-fq-reader-runtime]')) continue;
      if (off('font')) { set(el, 'font-family', family); set(el, 'font-weight', number(o.fontWeight, 400)); set(el, 'font-style', 'normal'); }
      if (off('size')) set(el, 'font-size', `${number(o.fontSize, 20)}px`);
      if (overrideColor) set(el, 'color', el.tagName === 'A' ? (o.accentColor || '#5577bb') : (o.color || '#222'));
      if (off('decoration')) { for (const key of ['background-image','box-shadow','text-shadow','border','text-decoration']) set(el, key, 'none'); set(el, 'background-color', 'transparent'); }
      if (off('paragraph') && /^(P|DIV|SECTION|ARTICLE|LI|BLOCKQUOTE|H[1-6])$/.test(el.tagName)) {
        set(el, 'margin-top', 0); set(el, 'margin-bottom', `${number(o.paragraphSpacingPx, number(o.paragraphSpacing, 12))}px`); set(el, 'padding', 0);
        set(el, 'line-height', number(o.lineHeight, 1.5)); set(el, 'letter-spacing', `${number(o.letterSpacing, 0)}px`);
        set(el, 'text-align', o.justify ? 'justify' : 'start'); set(el, 'text-indent', `${number(o.indent, 2)}em`);
      }
    }
    if (o.paged && off('paragraph')) {
      // A full-width illustration is not a line of prose. Its containing
      // paragraph may include a link or span around the image.
      for (const image of body.querySelectorAll('img,svg')) {
        const block = image.closest('p,div,section,article,li,blockquote');
        if (block && !block.textContent.trim()) set(block, 'text-indent', 0);
      }
    }
    if (off('title')) for (const el of body.querySelectorAll('h1,h2,h3,h4,h5,h6')) {
      set(el, 'font-family', titleFamily); set(el, 'font-size', `${number(o.titleSize, o.fontSize || 20)}px`); set(el, 'font-weight', number(o.titleWeight, 600));
      set(el, 'color', o.titleColor || o.color || '#222'); set(el, 'line-height', number(o.titleLineHeight, o.lineHeight || 1.5)); set(el, 'text-align', o.titleAlign || 'start');
      set(el, 'margin-top', `${number(o.titleTop, 0)}px`); set(el, 'margin-bottom', `${number(o.titleBottom, 0)}px`); set(el, 'text-indent', 0); set(el, 'letter-spacing', `${number(o.titleLetterSpacing, number(o.letterSpacing, 0))}px`);
      if (o.titleHidden) set(el, 'display', 'none');
    } else if (overrideColor) {
      for (const el of body.querySelectorAll('h1,h2,h3,h4,h5,h6')) {
        set(el, 'color', o.titleColor || o.color || '#222');
      }
    }
    if (off('initial')) {
      css += 'body *::first-letter{initial-letter:normal!important;float:none!important;font-size:inherit!important;font-family:inherit!important;font-weight:inherit!important;line-height:inherit!important;color:inherit!important;margin:0!important;padding:0!important;background:none!important;vertical-align:baseline!important}';
      for (const el of body.querySelectorAll('[class*="dropcap"],[class*="drop-cap"],[class*="initial"]')) {
        for (const key of ['float','font-size','font-family','font-weight','line-height','color','margin','padding']) set(el, key, key === 'float' ? 'none' : key === 'margin' || key === 'padding' ? '0' : 'inherit');
      }
    }
    // A full-width figure must not inherit the app's first-line indent from its section.
    if (off('paragraph')) css += 'body figure{text-indent:0!important}';
    css += `body img,body svg{max-width:100%!important;max-height:${Math.max(1, viewportHeight()-number(o.paddingTop,0)-number(o.paddingBottom,0))}px!important;object-fit:contain}`;
    if(off('color'))css+=`a{color:${o.accentColor||'#5577bb'}!important}`;
    if (o.paged) {
      set(root, 'height', `${innerHeight}px`); set(root, 'overflow', 'hidden');
      set(body, 'height', `${innerHeight}px`); set(body, 'width', `${innerWidth}px`);
      set(body, 'column-count', number(o.columns, 1) === 2 ? 2 : 1); set(body, 'column-gap', `${number(o.paddingLeft,0)+number(o.paddingRight,0)}px`); set(body, 'column-fill', 'auto');
      set(body, 'overflow', 'hidden');
      set(body, 'scroll-behavior', 'auto'); set(body, 'scroll-snap-type', 'none');
      set(body, 'overflow-anchor', 'none');
      css += `
        body p,body li{orphans:2;widows:2}
        body *{overflow-wrap:anywhere!important}`;
    } else {
      set(root, 'height', 'auto'); set(root, 'overflow-x', 'hidden'); set(root, 'overflow-y', o.embedded ? 'hidden' : 'auto');
      set(body, 'height', 'auto'); set(body, 'width', '100%'); set(body, 'column-count', 'auto');
    }
    style.textContent = css;
  }
  function columnStride() {
    return innerWidth / (number(options.columns, 1) === 2 ? 2 : 1);
  }
  // Multicol scrollWidth includes overflowing descendants, even if there
  // is no new column. Reflow the source boxes before counting pages or
  // mapping offsets. Do not clip a long line (it would become unreadable).
  function constrainColumns() {
    const stride = columnStride();
    const inset = number(options.paddingLeft, 0);
    const columnWidth = Math.max(1, stride - inset - number(options.paddingRight, 0));
    const scroll = pageX();
    const crossesColumn = el => {
      const rect = el.getBoundingClientRect(), x = rect.left + scroll;
      const start = Math.floor((x + .5) / stride) * stride + inset;
      return x < start - .5 || x + rect.width > start + columnWidth + .5;
    };
    const changes = [];
    const tables = [];
    // Gather computed values first. Interleaved writes would lay out the
    // entire chapter once for every element with a publisher override.
    for (const el of document.body.querySelectorAll('*')) {
      if (!el.style || el.ownerSVGElement || el.hasAttribute('data-fq-reader-runtime')) continue;
      const s = getComputedStyle(el);
      if (s.display === 'none') continue;
      const fix = (key, value) => changes.push([el, key, value]);
      if (s.whiteSpace === 'pre') fix('white-space', 'pre-wrap');
      if (s.whiteSpace === 'nowrap') fix('white-space', 'normal');
      // Fixed boxes and ink outside the border box bypass the column gap.
      if (s.position === 'fixed') fix('position', 'static');
      if (s.boxShadow !== 'none') fix('box-shadow', 'none');
      if (s.textShadow !== 'none') fix('text-shadow', 'none');
      if (s.transform !== 'none' && crossesColumn(el)) fix('transform', 'none');
      if (s.position === 'relative' && s.left !== 'auto' && crossesColumn(el)) {
        fix('left', 'auto');
        fix('right', 'auto');
      }

      const left = parseFloat(s.marginLeft) || 0, right = parseFloat(s.marginRight) || 0;
      if (left < 0 || left >= columnWidth) fix('margin-left', '0');
      if (right < 0 || right >= columnWidth) fix('margin-right', '0');
      if (el.tagName === 'TABLE') tables.push(el);
      // A text-only MathML token can occupy the full column plus the
      // first-line indent. Leave actual mathematical expressions intact.
      if (el.matches('math') && el.children.length === 1 &&
          el.firstElementChild.matches('mtext') && el.firstElementChild.style && crossesColumn(el)) {
        fix('display', 'inline');
        changes.push([el.firstElementChild, 'display', 'inline']);
      }
      if (s.display === 'inline' || el.matches('img,svg')) continue;
      const indent = s.display === 'inline-block'
        ? Math.max(0, parseFloat(getComputedStyle(el.parentElement).textIndent) || 0) : 0;
      const extra = indent + (left > 0 && left < columnWidth ? left : 0) +
        (right > 0 && right < columnWidth ? right : 0);
      if (el.offsetWidth + extra > columnWidth + .5) {
        fix('box-sizing', 'border-box');
        fix('min-width', '0');
        fix('max-width', extra ? `calc(100% - ${extra}px)` : '100%');
      }
    }
    for (const [el, key, value] of changes) el.style.setProperty(key, value, 'important');

    // A table with more columns than can fit even one glyph per cell
    // cannot shrink using table layout. Keep each row together in DOM
    // order and let its cells wrap onto additional lines.
    const wide = tables.filter(table => table.offsetWidth > columnWidth + .5);
    for (const table of wide) {
      table.style.setProperty('display', 'block', 'important');
      for (const el of table.querySelectorAll('thead,tbody,tfoot,tr,th,td,caption')) {
        el.style.setProperty('display', el.matches('th,td') ? 'inline-block' : 'block', 'important');
        el.style.setProperty('width', 'auto', 'important');
        el.style.setProperty('max-width', '100%', 'important');
        el.style.setProperty('box-sizing', 'border-box', 'important');
      }
    }
  }
  // A percentage max-width ignores first-line indentation, borders and
  // publisher offsets. Fit only overflowing images, before indexing pages.
  function columnImageLimits() {
    if (!options.paged) return [];
    const stride = columnStride();
    const scroll = pageX(), padding = number(options.paddingRight, 0);
    const changes = [];
    for (const image of document.body.querySelectorAll('img,svg')) {
      if (image.ownerSVGElement) continue;
      const rect = image.getBoundingClientRect();
      if (!usable(rect)) continue;
      const left = rect.left + scroll;
      const available = (Math.floor((left + .5) / stride) + 1) * stride - padding - left;
      if (available > 0 && rect.width > available) changes.push([image, available]);
    }
    return changes;
  }
  function adaptPublisherViewport() {
    if(!options.embedded)return;
    const units=value=>String(value).replace(/url\((?:[^()"']|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')*\)|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|(-?(?:\d+(?:\.\d*)?|\.\d+))([sld]?v(?:min|max|h|w))\b/gi,(match,n,unit)=>{
      if(n===undefined)return match;
      const kind=unit.toLowerCase().replace(/^[sld](?=v)/,''),w=innerWidth,h=viewportHeight(),base=kind==='vh'?h:kind==='vw'?w:kind==='vmin'?Math.min(w,h):Math.max(w,h);
      return number(n,0)*base/100+'px';
    });
    const declaration=(decl,persistent)=>{
      let saved=publisherViewportStyles.get(decl);
      if(!saved){saved=new Map();for(const key of Array.from(decl)){const value=decl.getPropertyValue(key);if(units(value)!==value)saved.set(key,{value,priority:decl.getPropertyPriority(key)});}if(persistent&&saved.size)publisherViewportStyles.set(decl,saved);}
      for(const [key,value] of saved)decl.setProperty(key,units(value.value),value.priority);
    };
    const media=list=>{
      if(!list)return;const query=publisherViewportMedia.get(list)||list.mediaText;
      if(/(?:height|aspect-ratio|orientation|\b[sld]?v(?:min|max|h|w)\b)/i.test(query)){publisherViewportMedia.set(list,query);list.mediaText=parent.matchMedia(query).matches?'all':'not all';}
    };
    const sheet=value=>{
      if(!value||value===style.sheet)return;
      try{media(value.media);for(const rule of Array.from(value.cssRules||[])){if(rule.style)declaration(rule.style,true);if(rule.media)media(rule.media);if(rule.styleSheet)sheet(rule.styleSheet);if(rule.cssRules)rules(rule.cssRules);}}catch(_){}
    };
    const rules=list=>{for(const rule of Array.from(list)){if(rule.style)declaration(rule.style,true);if(rule.media)media(rule.media);if(rule.styleSheet)sheet(rule.styleSheet);if(rule.cssRules)rules(rule.cssRules);}};
    for(const value of Array.from(document.styleSheets))sheet(value);
    for(const element of document.querySelectorAll('[style]'))if(!element.closest('[data-fq-reader-runtime]'))declaration(element.style,false);
  }
  function signature() { const s = options.paged ? document.body : document.scrollingElement || document.documentElement; return [innerWidth,viewportHeight(),s.scrollWidth,options.embedded ? contentHeight() : s.scrollHeight].join('/'); }
  async function settle(target, reason, nextOptions) {
    // A paged scroll is synchronous, but its tagged report waits two frames.
    // Anchor a concurrent reflow in the destination using the old layout.
    if (movingPage && !busy) {
      dimensions();
      rememberVisibleOffset(visibleBounds());
      target = savedOffset;
      movingPage = false;
    }
    if (nextOptions) options = nextOptions;
    const mine = ++generation; busy = true; layoutRevision++;
    pageEntries = null; clearTimeout(scrollTimer);
    send({ type: 'layout', moving: true, reason });
    try {
      readerStyles();adaptPublisherViewport();applyProjectedStyles();applyBubbles();
      try { await Promise.race([document.fonts.ready, new Promise(resolve => setTimeout(resolve, 2500))]); } catch (_) {}
      if(document.fonts)for(const face of document.fonts)if(face.status==='error'&&(projectionFonts.has(face.family.replace(/^['"]|['"]$/g,''))||/^fq-reader-(body|title)$/.test(face.family.replace(/^['"]|['"]$/g,''))))throw new Error('阅读字体加载失败: '+face.family);
      if (reason !== 'style') await Promise.all(Array.from(document.images).filter(image => !image.complete).map(image => new Promise(resolve => {
        image.addEventListener('load', resolve, { once: true }); image.addEventListener('error', resolve, { once: true }); setTimeout(resolve, 1500);
      })));
      await raf(); await raf(); if (mine !== generation) return;
      if (options.paged) constrainColumns();
      // Batch writes to avoid a forced layout per image.
      for (const [image, available] of columnImageLimits()) {
        image.style.setProperty('box-sizing', 'border-box', 'important');
        image.style.setProperty('min-width', '0', 'important');
        image.style.setProperty('max-width', `min(100%, ${available}px)`, 'important');
      }
      go(target); await raf(); await raf(); if (mine !== generation) return;
      busy = false; layoutSignature = signature();
      const ready = report('ready', false, requestId);
      const pending = deferredMove;
      deferredMove = null;
      requestId = null;
      if (pending) {
        move(pending);
      } else {
        send(Object.assign({}, ready, {type:'position'}));
        selectionChanged();
      }
    } catch (error) {
      if (mine === generation) {
        busy = false;
        fail('LAYOUT_FAILED', error.message, deferredMove && deferredMove.requestId);
        deferredMove = null;
        requestId = null;
      }
    }
  }
  function scheduleReflow(reason) {
    pageEntries = null;
    // An image loaded after the layout timeout can spill into an existing
    // column without changing scrollWidth.
    const lateImage = reason === 'image' && !busy && options.paged;
    clearTimeout(reflowTimer);
    reflowTimer = setTimeout(() => {
      if (signature() !== layoutSignature || reason === 'font' || reason === 'stylesheet' ||
          (lateImage && !busy && columnImageLimits().length)) settle(savedOffset, reason);
    }, 70);
  }
  function gesture(active) {
    clearTimeout(gestureTimer);
    if (active !== userGesture) { userGesture = active; send({ type: 'gesture', active }); }
    if (active && !pointerDown) gestureTimer = setTimeout(() => gesture(false), 140);
  }
  function selectionChanged() {
    if (busy) return;
    const selected = getSelection();
    if (!selected || selected.isCollapsed || !selected.rangeCount) { send({ type: 'selection', collapsed: true, text: '', start: null, end: null, rect: null, rects: [] }); return; }
    const selectedRange = selected.getRangeAt(0); let start = null, end = null;
    for (const entry of entries) {
      if (!selectedRange.intersectsNode(entry.node)) continue;
      const a = selectedRange.startContainer === entry.node ? selectedRange.startOffset : 0;
      const b = selectedRange.endContainer === entry.node ? selectedRange.endOffset : entry.node.length;
      if (b <= a) continue;
      const from = toSource(entry, a, 'start'), to = toSource(entry, b, 'end');
      if (from !== null) start = start === null ? from : Math.min(start, from);
      if (to !== null) end = end === null ? to : Math.max(end, to);
    }
    const boxes = Array.from(selectedRange.getClientRects()).filter(visible);
    send({ type: 'selection', collapsed: start === null || end === null || end <= start, text: selected.toString(), start, end, rect: union(boxes), rects: boxes.map(rectJson), anchorRect: boxes.length ? rectJson(boxes[0]) : null, focusRect: boxes.length ? rectJson(boxes[boxes.length - 1]) : null });
  }
  function hit(x, y) {
    let node = null, offset = 0;
    if (document.caretRangeFromPoint) { const range = document.caretRangeFromPoint(x,y); if (range) { node=range.startContainer; offset=range.startOffset; } }
    else if (document.caretPositionFromPoint) { const point = document.caretPositionFromPoint(x,y); if (point) { node=point.offsetNode; offset=point.offset; } }
    if (byText.has(node)) return toSource(byText.get(node),offset,'start');
    const target = document.elementFromPoint(x,y), item = media.find(value => value.el === target || value.el.contains(target));
    return item ? item.from : null;
  }
  function sourceForElement(element) {
    if (!element) return null;
    const values = [];
    for (const entry of entries) if (element === entry.node.parentElement || element.contains(entry.node)) for (const run of entry.runs) values.push(run.from);
    for (const item of media) if (item.el === element || element.contains(item.el)) values.push(item.from);
    if (values.length) return Math.min(...values);
    for (const entry of entries) if (element.compareDocumentPosition(entry.node) & Node.DOCUMENT_POSITION_FOLLOWING) {
      if (entry.runs.length) return entry.runs[0].from;
    }
    return null;
  }
  function linkPayload(link, payload) {
    const url = link.href || link.getAttribute('href') || ''; let targetOffset = null;
    try {
      const target = new URL(url, location.href), current = new URL(location.href);
      if (target.origin === current.origin && target.pathname === current.pathname && target.hash) {
        const name = decodeURIComponent(target.hash.slice(1));
        targetOffset = sourceForElement(document.getElementById(name) || Array.from(document.getElementsByName(name))[0]);
      }
    } catch (_) {}
    return Object.assign(payload,{type:'link',url,sourceOffset:targetOffset,tappedSourceOffset:payload.sourceOffset});
  }
  function clickAt(event, type) {
    if (busy || suppressClick) return;
    const selected = getSelection(); if (type === 'tap' && selected && !selected.isCollapsed) return;
    const target = event.target instanceof Element ? event.target : event.target.parentElement;
    const bubble=target&&target.closest('[data-fq-reader-bubble]');
    if(bubble){if(type==='tap'){const item=bubble.__fqBubble;send({type:'paragraphComment',paraIndex:item.paraIndex,count:item.count,start:item.start,end:item.end,sourceOffset:item.start,offset:item.start,x:event.clientX,y:event.clientY,rect:rectJson(bubble.getBoundingClientRect())});}return;}
    const sourceOffset = hit(event.clientX,event.clientY);
    const payload = { type, x:event.clientX, y:event.clientY, sourceOffset, offset:sourceOffset };
    const image = target && target.closest('img,svg'), link = target && target.closest('a[href]');
    const way=String(options.imageClickWay||'0'),click=image&&image.getAttribute('click');
    let imageUrl=image&&(image.currentSrc||image.src||image.getAttribute('href')||''),svg=null,actionUrl=null;
    if(image&&image.tagName.toLowerCase()==='svg'&&!imageUrl){
      const nested=image.querySelector('image'),href=nested&&(nested.getAttribute('href')||nested.getAttributeNS('http://www.w3.org/1999/xlink','href'));
      if(href){try{imageUrl=new URL(href,location.href).href;}catch(_){}}
      else{svg=new XMLSerializer().serializeToString(image);imageUrl='data:image/svg+xml;charset=utf-8,'+encodeURIComponent(svg);}
    }
    if(click){
      const raw=click.trim().replace(/^(['"])(.*)\1$/,'$2');
      if(/^(https?:\/\/|epub-resource:\/|\/|#|\.{1,2}\/)/i.test(raw)||/^[^\s()'";]+\.(?:x?html?|svg|png|jpe?g|webp)(?:[?#].*)?$/i.test(raw)){
        try{const url=new URL(raw,location.href);if(['http:','https:','epub-resource:'].includes(url.protocol))actionUrl=url.href;}catch(_){}
      }
    }
    const imageEvent=(previewOnly=false)=>{
      if(!imageUrl){fail('EMPTY_IMAGE_URL','图片没有可预览的资源地址');return;}
      send(Object.assign(payload,{type:'image',url:imageUrl,click:previewOnly?null:click||null,actionUrl:previewOnly?null:actionUrl,svg,unsupportedClick:!previewOnly&&!!click&&!actionUrl}));
    };
    if (image && options.imageClick !== false && way !== '3') {
      if (way === '1' && type === 'tap') { imageEvent(true);return; }
      if (way === '4' && type === 'tap') return;
      if (way === '4' ? type === 'doubleTap' : type === 'tap' && (way === '0' || click)) {
        imageEvent();return;
      }
    }
    if (type === 'tap' && link) send(linkPayload(link,payload));
    else send(payload);
  }
  async function move(command) {
    // Android serializes navigation. One command can be in transit when
    // layout starts; run it after go(target) restores the reflow anchor.
    if (busy) { deferredMove = command; return; }
    if (options.paged) clearTimeout(scrollTimer);
    requestId = command.requestId || null;
    const id = requestId, max = dimensions();
    const name = command.name;
    try {
      if (name === 'next' || name === 'previous') {
        const direction = name === 'next' ? 1 : -1, current = options.paged ? pageX() : scrollY;
        if (direction > 0 ? current >= max - 1 : current <= 1) { send({type:'boundary',direction,requestId:id,offset:savedOffset}); requestId=null; return; }
        scrollReaderTo(options.paged ? clamp((page+direction)*width,0,max) : 0, options.paged ? 0 : clamp(scrollY+direction*height*.85,0,max));
      } else if (name === 'page') {
        const target = clamp(Math.floor(number(command.index,0)),0,pages-1); scrollReaderTo(options.paged ? target*width : 0,options.paged ? 0 : Math.min(max,target*height));
      } else if (name === 'fraction') {
        const fraction = clamp(number(command.fraction,0),0,1); scrollReaderTo(options.paged ? Math.round(fraction*(pages-1))*width : 0,options.paged ? 0 : max*fraction);
      } else if (name === 'scrollAdvance') {
        if (options.paged) throw new Error('scrollAdvance 仅支持滚动排版');
        const delta = number(command.delta,number(command.amount,height*.1));
        if (delta > 0 && scrollY >= max-1) {send({type:'boundary',direction:1,requestId:id,offset:savedOffset});requestId=null;return;}
        scrollTo(0,clamp(scrollY+delta,0,max));
      } else {
        const offset=command.fragment ? fragmentSource(command.fragment) : number(command.offset,0);
        if(offset===null)throw new Error('链接锚点没有可验证的源位置: '+command.fragment);
        go(offset);
      }
      const revision = generation;
      movingPage = !!options.paged;
      await raf(); await raf();
      if (revision === generation && id === requestId && !busy) {
        movingPage = false;
        report('position',false,id); requestId=null; selectionChanged();
      }
    } catch(error) { fail('NAVIGATION_FAILED',error.message,id); if(requestId===id)requestId=null; }
  }
  function command(value) {
    const name=value.name;
    if (['next','previous','go','goTo','page','fraction','scrollAdvance'].includes(name)) { move(value); return; }
    if(name==='clearSelection') { getSelection().removeAllRanges(); selectionChanged(); return; }
    if(name==='decorations') {
      ranges=Array.isArray(value.ranges)?value.ranges:[];renderPaint();
      const spoken=ranges.find(item=>item.type==='tts'||item.type==='narration');
      if(value.follow&&spoken&&!rectsFor(spoken.start,spoken.end).some(visible))move({name:'goTo',offset:spoken.start,requestId:value.requestId});
      return;
    }
    if(name==='getRect') {
      const fragment=value.fragment?fragmentSource(value.fragment):null;
      if(value.fragment&&fragment===null){fail('UNMAPPED_FRAGMENT','链接锚点没有可验证的源位置: '+value.fragment,value.requestId);return;}
      const start=fragment===null?number(value.start,number(value.offset,0)):fragment,end=number(value.end,start),boxes=rectsFor(start,end);
      return send({type:'rect',requestId:value.requestId||null,start,end,mapped:boxes.length>0,visible:boxes.some(visible),rect:union(boxes),rects:boxes.map(rectJson)});
    }
    if(name==='refresh'){requestId=value.requestId||null;settle(savedOffset,'refresh');return;}
    fail('UNSUPPORTED_COMMAND','不支持的 EPUB 命令: '+name,value.requestId);
  }
  function boot(value) {
    identity={docKey:value.docKey,contentRevision:value.contentRevision,section:value.section}; options=value.options||{};
    try {
      bind(value.projection||{});
      for(const el of document.querySelectorAll('*')) original.set(el,el.getAttribute('style'));
      style=document.createElement('style');style.id='fq-reader-runtime';document.head.appendChild(style);
      paint=document.createElement('div');paint.id='fq-reader-paint';paint.setAttribute('aria-hidden','true');
      Object.assign(paint.style,{position:'fixed',inset:'0',pointerEvents:'none',zIndex:'2147483646',overflow:'hidden'});document.documentElement.appendChild(paint);
      // Interactive chapters can reveal runs without changing the column count.
      // Observe only content attributes, never the reader's highlight layers.
      const invalidatePages = () => { pageEntries = null; };
      new MutationObserver(invalidatePages).observe(document.body, {
        subtree:true, attributes:true, attributeFilter:['open','hidden']
      });
      document.addEventListener('change', invalidatePages, true);
      document.addEventListener('selectionchange',selectionChanged);
      addEventListener('scroll',()=>{
        if (busy || options.paged) return;
        if(userGesture){clearTimeout(gestureTimer);if(!pointerDown)gestureTimer=setTimeout(()=>gesture(false),140);}
        report('position',true,null);clearTimeout(scrollTimer);scrollTimer=setTimeout(()=>{report('position',false,null);selectionChanged();},100);
      },{passive:true});
      addEventListener('resize',()=>scheduleReflow('resize'));
      document.addEventListener('load',event=>{if(event.target instanceof HTMLImageElement)scheduleReflow('image');else if(event.target instanceof HTMLLinkElement)scheduleReflow('stylesheet');},true);
      document.addEventListener('error',event=>{if(event.target instanceof HTMLImageElement)scheduleReflow('image-error');},true);
      if(document.fonts&&document.fonts.addEventListener)document.fonts.addEventListener('loadingdone',()=>scheduleReflow('font'));
      if(window.ResizeObserver)new ResizeObserver(()=>{if(!busy&&signature()!==layoutSignature)scheduleReflow('resize-observer');}).observe(document.body);
      document.addEventListener('touchstart',event=>{
        if(!event.touches.length)return;
        downWindowScroll=options.embedded&&event.touches.length===1?parent.scrollY:null;
        pointerDown=true;moved=false;suppressClick=false;downX=event.touches[0].clientX;downY=event.touches[0].clientY;downAt=Date.now();
      },{passive:true});
      document.addEventListener('touchmove',event=>{if(!event.touches.length)return;if(Math.hypot(event.touches[0].clientX-downX,event.touches[0].clientY-downY)>number(options.pageTouchSlop,8)){moved=true;gesture(true);}},{passive:true});
      document.addEventListener('touchend',event=>{
        pointerDown=false;if(userGesture)gestureTimer=setTimeout(()=>gesture(false),140);
        if (!moved && event.changedTouches.length && Date.now()-downAt<450 && Math.hypot(event.changedTouches[0].clientX-downX,event.changedTouches[0].clientY-downY)<=number(options.pageTouchClick,12)) {
          const touch=event.changedTouches[0], now=Date.now();
          const doubleTap = options.doubleTap || (String(options.imageClickWay) === '4' &&
            event.target instanceof Element && event.target.closest('img,svg'));
          if (doubleTap && now-lastTapAt<300 && Math.hypot(touch.clientX-lastTapX,touch.clientY-lastTapY)<30) {
            clearTimeout(clickTimer);lastTapAt=0;
            clickAt({clientX:touch.clientX,clientY:touch.clientY,target:event.target},'doubleTap');
            getSelection().removeAllRanges();suppressClick=true;setTimeout(()=>{suppressClick=false;},350);return;
          }
          lastTapAt=now;lastTapX=touch.clientX;lastTapY=touch.clientY;
        }
        const selected=getSelection();if(!event.changedTouches.length||selected&&!selected.isCollapsed||Date.now()-downAt>800)return;
        const dx=event.changedTouches[0].clientX-downX,dy=event.changedTouches[0].clientY-downY;
        if(!options.paged){
          if(downWindowScroll!==null&&moved&&!event.touches.length&&Math.abs(dy)>Math.max(24,number(options.pageTouchSlop,8)*3,Math.abs(dx)*1.5)){
            send({type:'edgeSwipe',direction:dy<0?1:-1,startScroll:downWindowScroll});
          }
          return;
        }
        if (moved && Math.abs(dx) > Math.max(24,number(options.pageTouchSlop,8)*3) && Math.abs(dx) > Math.abs(dy)*1.5) {
          // A compatibility click lands in the opposite tap zone after a swipe.
          // Cancel it at the source, even if the next touch starts immediately.
          if (event.cancelable) event.preventDefault();
          suppressClick = true;
          setTimeout(() => { suppressClick = false; }, 350);
          send({type:'turnRequest',direction:dx<0?1:-1});
        }
      },{passive:false});
      document.addEventListener('touchcancel',()=>{pointerDown=false;gesture(false);},{passive:true});
      document.addEventListener('click',event=>{const target=event.target instanceof Element?event.target:null;if(target&&target.closest('a[href]'))event.preventDefault();clearTimeout(clickTimer);if(options.doubleTap)clickTimer=setTimeout(()=>clickAt(event,'tap'),310);else clickAt(event,'tap');});
      document.addEventListener('dblclick',event=>{event.preventDefault();clearTimeout(clickTimer);clickAt(event,'doubleTap');});
      const offset = number(value.offset, 0);
      savedOffset = offset < 0 ? -1 : clamp(offset, 0, sourceLength);
      settle(savedOffset, 'prepare');
    }catch(error){busy=false;fail('PROJECTION_FAILED',error.message);}
  }
  function fragmentSource(fragment) {
    let name=String(fragment||'').replace(/^#/,'');
    try{name=decodeURIComponent(name);}catch(_){}
    return sourceForElement(document.getElementById(name)||Array.from(document.getElementsByName(name))[0]);
  }
  function measure(start,end) {
    const boxes=rectsFor(start,end===undefined?start:end);
    return {mapped:boxes.length>0,rect:union(boxes),rects:boxes.map(rectJson)};
  }
  function view(top,bottom) {
    clipTop=Math.max(0,top);clipBottom=Math.max(clipTop,bottom);dimensions();
    const bounds=visibleBounds();savedOffset=bounds[0];renderPaint();
    return {offset:bounds[0],endOffset:bounds[1],sourceLength,textLength:sourceLength};
  }
  function bootWindow(value) {
    if(windowController){windowController.prepare(value);return;}
    const state={documents:[],options:value.options||{},busy:true,revision:0,token:0,anchor:null,lastAnchor:null,activeKey:value.activeDocKey,
      hasPrevious:false,hasNext:false,edgeKey:'',edges:new Set(),scrollTimer:null,gestureTimer:null,userGesture:false,waiters:[],layoutRequestId:null,lockedKey:null};
    const container=document.createElement('main');container.id='fq-reader-window';resetChildren(document.body, [container]);
    const windowStyle=document.createElement('style');windowStyle.textContent='html,body{margin:0!important;padding:0!important;width:100%!important;overflow-x:hidden!important;overflow-anchor:none!important}#fq-reader-window{display:block!important;margin:0!important;padding:0!important}#fq-reader-window>div{display:block!important;margin:0!important;padding:0!important;border:0!important;width:100%!important;overflow:hidden!important}#fq-reader-window iframe{display:block!important;border:0!important;width:100%!important;margin:0!important;padding:0!important}';document.head.appendChild(windowStyle);
    const active=()=>state.documents.find(item=>item.docKey===state.activeKey)||state.documents[0];
    const child=item=>item&&item.frame.contentWindow&&item.frame.contentWindow.__fqEpub;
    const same=(a,b)=>a.docKey===b.docKey&&String(a.contentRevision)===String(b.contentRevision);
    const emit=(event,item)=>{
      item=item||active();if(!item)return;
      const result=Object.assign({docKey:item.docKey,contentRevision:item.contentRevision,section:item.section,layoutRevision:state.revision},event);
      try{FqReader.event(JSON.stringify(result));}catch(_){}
      return result;
    };
    const maxScroll=()=>Math.max(0,(document.scrollingElement||document.documentElement).scrollHeight-innerHeight);
    const applyBackground=()=>{
      const color=state.options.transparentBackground?'transparent':state.options.background||'transparent';
      document.documentElement.style.setProperty('background-color',color,'important');document.body.style.setProperty('background-color',color,'important');
    };
    const childOptions=()=>Object.assign({},state.options,{paged:false,embedded:true,viewportHeight:Math.max(1,innerHeight)});
    function currentDocument(){
      const locked=state.documents.find(item=>item.docKey===state.lockedKey);
      if(locked){const box=locked.host.getBoundingClientRect();if(box.bottom>0&&box.top<innerHeight)return locked;}
      return state.documents.find(item=>{const box=item.host.getBoundingClientRect();return box.bottom>1&&box.top<innerHeight;})||active();
    }
    function captureAnchor(){
      const item=currentDocument();if(!item||!item.ready||!child(item))return state.lastAnchor;
      const box=item.host.getBoundingClientRect(),bounds=child(item).view(Math.max(0,-box.top),Math.min(item.height,innerHeight-box.top));
      const point=child(item).measure(bounds.offset,bounds.offset).rect;
      return {docKey:item.docKey,offset:bounds.offset,viewportY:point?box.top+point.top:Math.max(0,box.top)};
    }
    function beginLayout(anchor,reason){
      if(!state.busy){state.anchor=anchor||captureAnchor()||state.lastAnchor;state.busy=true;state.revision++;emit({type:'layout',moving:true,reason});}
      else if(anchor)state.anchor=anchor;
    }
    function requestEdge(direction,id){
      const available=direction<0?state.hasPrevious:state.hasNext;
      const event={type:available?'windowBoundary':'boundary',direction,requestId:id||null};
      if(id||!state.edges.has(direction)){state.edges.add(direction);emit(event,direction<0?state.documents[0]:state.documents[state.documents.length-1]);}
    }
    function reportWindow(type,moving,id,forced){
      if(state.busy)return null;
      const item=forced||currentDocument();if(!item||!item.ready||!child(item))return null;
      state.activeKey=item.docKey;
      const box=item.host.getBoundingClientRect(),viewport=Math.max(1,innerHeight),chapterMax=Math.max(0,item.height-viewport);
      const bounds=child(item).view(Math.max(0,-box.top),Math.max(0,Math.min(item.height,viewport-box.top)));
      for(const other of state.documents)if(other!==item&&other.ready&&child(other)){
        const otherBox=other.host.getBoundingClientRect();child(other).view(Math.max(0,-otherBox.top),Math.max(0,Math.min(other.height,viewport-otherBox.top)));
      }
      const scroll=clamp(-box.top,0,chapterMax),count=Math.max(1,Math.ceil((chapterMax-.5)/viewport)+1);
      const point=child(item).measure(bounds.offset,bounds.offset).rect,anchorRect=translateRect(point,box.top);
      const result=emit(Object.assign({type:type||'position',authoritative:true,moving:!!moving,requestId:id||null,scroll,maxScroll:chapterMax,viewportHeight:viewport,viewportWidth:innerWidth,viewportY:anchorRect?anchorRect.top:box.top,anchorRect,pageIndex:clamp(chapterMax>0&&scroll>=chapterMax-1?count-1:Math.floor(scroll/viewport),0,count-1),pageCount:count},bounds),item);
      state.lastAnchor={docKey:item.docKey,offset:bounds.offset,viewportY:anchorRect?anchorRect.top:Math.max(0,box.top)};
      if(scrollY<viewport*.65&&state.hasPrevious)requestEdge(-1);
      if(maxScroll()-scrollY<viewport*.65&&state.hasNext)requestEdge(1);
      return result;
    }
    async function finishLayout(){
      if(!state.documents.length||state.documents.some(item=>!item.ready))return;
      const token=++state.token;await raf();await raf();if(token!==state.token||state.documents.some(item=>!item.ready))return;
      const anchor=state.anchor||state.lastAnchor||{docKey:state.activeKey,offset:0,viewportY:0};
      const item=state.documents.find(doc=>doc.docKey===anchor.docKey)||active();
      if(item&&child(item)){
        const offset=number(anchor.offset,0),point=offset<0?null:child(item).measure(offset,offset).rect;
        const top=item.host.offsetTop+(offset<0?Math.max(0,item.height-innerHeight):point?point.top:0)-number(anchor.viewportY,0);
        scrollTo(0,clamp(top,0,maxScroll()));
      }
      await raf();await raf();if(token!==state.token||state.documents.some(item=>!item.ready))return;
      state.busy=false;state.anchor=null;reportWindow('ready',false);reportWindow('position',false,state.layoutRequestId);state.layoutRequestId=null;
      for(const resolve of state.waiters.splice(0))resolve();
    }
    function translateRect(rect,top){return rect?Object.assign({},rect,{top:rect.top+top,bottom:rect.bottom+top}):null;}
    function childEvent(event,source){
      const item=state.documents.find(doc=>same(doc,event)&&doc.frame.contentWindow===source);if(!item)return;
      if(event.type==='layout'){
        beginLayout(null,event.reason||'chapter-reflow');item.ready=false;state.token++;return;
      }
      if(event.type==='ready'){
        beginLayout(null,'chapter-size');item.height=Math.max(1,number(event.contentHeight,innerHeight));item.frame.style.height=item.height+'px';item.ready=true;
        clearTimeout(item.timeout);child(item).command({name:'decorations',ranges:item.decorations||[]});finishLayout();return;
      }
      if(event.type==='position')return;
      if(event.type==='gesture'){
        clearTimeout(state.gestureTimer);
        if(event.active){state.lockedKey=null;if(!state.userGesture){state.userGesture=true;emit({type:'gesture',active:true},item);}}
        else state.gestureTimer=setTimeout(()=>{if(state.userGesture){state.userGesture=false;emit({type:'gesture',active:false},currentDocument());}},150);
        return;
      }
      if(event.type==='error'){emit(Object.assign({},event,{layoutRevision:state.revision}),item);return;}
      if(state.busy)return;
      if(event.type==='edgeSwipe'){
        // A failed preload leaves no scrollable content beyond this edge.
        // Only a new swipe starting there may advance to the saved chapter.
        const direction=event.direction,edge=direction<0?0:maxScroll();
        if((direction<0?state.hasPrevious:state.hasNext)||Math.abs(event.startScroll-edge)>1||Math.abs(scrollY-edge)>1)return;
        emit({type:'boundary',direction,swipe:true},direction<0?state.documents[0]:state.documents[state.documents.length-1]);
        return;
      }
      const interaction=['tap','doubleTap','link','image','paragraphComment'].includes(event.type)||event.type==='selection'&&!event.collapsed;
      if(event.type==='selection'){
        if(event.collapsed){if(state.lockedKey===item.docKey)state.lockedKey=null;}
        else state.lockedKey=item.docKey;
      }
      if(interaction)reportWindow('position',false,null,item);
      const top=item.host.getBoundingClientRect().top,result=Object.assign({},event,{layoutRevision:state.revision});
      for(const key of ['rect','anchorRect','focusRect'])if(result[key])result[key]=translateRect(result[key],top);
      if(Array.isArray(result.rects))result.rects=result.rects.map(rect=>translateRect(rect,top));
      if(typeof result.y==='number')result.y+=top;
      if(event.type==='link'&&event.sourceOffset===null){
        try{
          const url=new URL(event.url,item.url),target=state.documents.find(doc=>new URL(doc.url,location.href).pathname===url.pathname);
          if(target&&target.ready&&url.hash){result.sourceOffset=child(target).fragmentSource(url.hash);result.targetDocKey=target.docKey;result.targetSection=target.section;result.targetContentRevision=target.contentRevision;}
        }catch(_){}
      }
      emit(result,item);
    }
    function prepareWindow(next){
      const saved=next.anchor||captureAnchor()||state.lastAnchor;
      beginLayout(saved,'prepare-window');state.busy=true;state.revision++;state.token++;
      state.options=next.options||state.options;state.activeKey=next.activeDocKey||saved&&saved.docKey||state.activeKey;
      state.hasPrevious=!!next.hasPrevious;state.hasNext=!!next.hasNext;applyBackground();
      const incoming=Array.isArray(next.documents)?next.documents:[],old=state.documents;
      const edgeKey=incoming.map(item=>item.docKey+':'+item.contentRevision).join('|')+'/'+state.hasPrevious+'/'+state.hasNext;
      if(edgeKey!==state.edgeKey){state.edgeKey=edgeKey;state.edges.clear();}
      for(const item of old)if(!incoming.some(doc=>same(item,doc))){clearTimeout(item.timeout);item.host.remove();}
      state.documents=incoming.map(doc=>{
        const existing=old.find(item=>same(item,doc));
        if(existing){existing.decorations=doc.decorations||[];existing.url=doc.url;return existing;}
        const host=document.createElement('div'),iframe=document.createElement('iframe');host.appendChild(iframe);
        iframe.setAttribute('scrolling','no');iframe.setAttribute('title',String(doc.chapterId||doc.docKey));iframe.style.height=Math.max(1,innerHeight)+'px';
        const item=Object.assign({},doc,{host,frame:iframe,ready:false,height:Math.max(1,innerHeight)});
        item.timeout=setTimeout(()=>{if(state.documents.includes(item)&&!item.ready)emit({type:'error',code:'FRAME_TIMEOUT',message:'EPUB 连续章节排版超时'},item);},15000);
        return item;
      });
      state.documents.forEach((item,index)=>{
        const at=container.children[index];if(at!==item.host)container.insertBefore(item.host,at||null);
        if(!item.frame.getAttribute('src'))item.frame.src=item.url;
        else if(item.ready&&child(item)){child(item).command({name:'decorations',ranges:item.decorations||[]});}
      });
      if(!state.documents.length){emit({type:'error',code:'EMPTY_WINDOW',message:'EPUB 连续章节窗口为空'});return;}
      finishLayout();
    }
    async function moveWindow(value){
      const id=value.requestId||null,name=value.name,item=state.documents.find(doc=>same(doc,value))||active();
      try{
        if(state.busy)await new Promise(resolve=>state.waiters.push(resolve));
        if(!item||!state.documents.includes(item)||!item.ready)throw new Error('目标章节不在当前连续窗口');
        const max=maxScroll(),direction=name==='previous'?-1:1;
        if(name==='next'||name==='previous'||name==='scrollAdvance'){
          const delta=name==='scrollAdvance'?number(value.delta,number(value.amount,innerHeight*.1)):direction*innerHeight*.85;
          if(delta>0?scrollY>=max-1:scrollY<=1){requestEdge(delta>0?1:-1,id);return;}
          scrollTo(0,clamp(scrollY+delta,0,max));
        }else if(name==='page')scrollTo(0,clamp(item.host.offsetTop+Math.min(Math.max(0,item.height-innerHeight),Math.max(0,Math.floor(number(value.index,0)))*innerHeight),0,max));
        else if(name==='fraction')scrollTo(0,clamp(item.host.offsetTop+Math.max(0,item.height-innerHeight)*clamp(number(value.fraction,0),0,1),0,max));
        else{
          const offset=value.fragment?child(item).fragmentSource(value.fragment):number(value.offset,0);
          if(offset===null)throw new Error('链接锚点没有可验证的源位置: '+value.fragment);
          const point=offset<0?null:child(item).measure(offset,offset).rect;
          if(!point&&offset>0)throw new Error('该源位置没有可验证的 DOM 投影');
          scrollTo(0,clamp(item.host.offsetTop+(offset<0?Math.max(0,item.height-innerHeight):point?point.top:0)-number(value.viewportY,0),0,max));
        }
        await raf();await raf();if(state.busy)await new Promise(resolve=>state.waiters.push(resolve));
        reportWindow('position',false,id);
      }catch(error){emit({type:'error',code:'NAVIGATION_FAILED',message:String(error.message),requestId:id},item);}
    }
    function windowCommand(value){
      const item=state.documents.find(doc=>same(doc,value));
      if(!item){emit({type:'error',code:'STALE_DOCUMENT',message:'EPUB 章节已离开连续窗口',requestId:value.requestId});return;}
      if(['next','previous','go','goTo','page','fraction','scrollAdvance'].includes(value.name)){moveWindow(value);return;}
      if(value.name==='clearSelection'){if(state.lockedKey===item.docKey)state.lockedKey=null;if(child(item))child(item).command(value);return;}
      if(value.name==='decorations'){
        item.decorations=Array.isArray(value.ranges)?value.ranges:[];
        if(item.ready&&child(item)){
          child(item).command(Object.assign({},value,{follow:false}));
          const spoken=item.decorations.find(mark=>mark.type==='tts'||mark.type==='narration');
          if(value.follow&&spoken){const box=item.host.getBoundingClientRect(),rects=child(item).measure(spoken.start,spoken.end).rects;if(!rects.some(rect=>rect.bottom+box.top>0&&rect.top+box.top<innerHeight))moveWindow(Object.assign({},value,{name:'goTo',offset:spoken.start}));}
        }
        return;
      }
      if(value.name==='getRect'){
        if(!item.ready||!child(item)){emit({type:'error',code:'NOT_READY',message:'目标章节布局尚未就绪',requestId:value.requestId},item);return;}
        const offset=value.fragment?child(item).fragmentSource(value.fragment):number(value.start,number(value.offset,0));
        if(offset===null){emit({type:'error',code:'UNMAPPED_FRAGMENT',message:'链接锚点没有可验证的源位置',requestId:value.requestId},item);return;}
        const end=number(value.end,offset),measured=child(item).measure(offset,end),top=item.host.getBoundingClientRect().top;
        const boxes=measured.rects.map(rect=>translateRect(rect,top));
        emit({type:'rect',requestId:value.requestId||null,start:offset,end,mapped:measured.mapped,visible:boxes.some(rect=>rect.bottom>0&&rect.top<innerHeight),rect:translateRect(measured.rect,top),rects:boxes},item);return;
      }
      if(value.name==='refresh'){state.layoutRequestId=value.requestId||null;applyWindow(state.options);return;}
      emit({type:'error',code:'UNSUPPORTED_COMMAND',message:'不支持的 EPUB 命令: '+value.name,requestId:value.requestId},item);
    }
    function applyWindow(next){
      state.options=next||state.options;
      clearTimeout(applyTimer);
      applyTimer=setTimeout(()=>{
        beginLayout(captureAnchor()||state.lastAnchor,'style');applyBackground();
        for(const item of state.documents){if(child(item)){item.ready=false;child(item).apply(childOptions());}}
      },24);
    }
    addEventListener('scroll',()=>{
      if(state.busy)return;
      if(state.userGesture){state.lockedKey=null;clearTimeout(state.gestureTimer);state.gestureTimer=setTimeout(()=>{state.userGesture=false;emit({type:'gesture',active:false},currentDocument());},160);}
      reportWindow('position',true);clearTimeout(state.scrollTimer);state.scrollTimer=setTimeout(()=>reportWindow('position',false),100);
    },{passive:true});
    addEventListener('resize',()=>applyWindow(state.options));
    windowController={prepare:prepareWindow,command:windowCommand,apply:applyWindow};window.__fqEpubWindow={childEvent};
    prepareWindow(value);
  }
  window.__fqEpub={boot,bootWindow,prepareWindow:bootWindow,measure,view,fragmentSource,
    apply(next){
      if(windowController)windowController.apply(next);
      else{
        clearTimeout(applyTimer);
        applyTimer=setTimeout(()=>{applyTimer=null;settle(savedOffset,'style',next);},24);
      }
    },
    command(value){if(windowController)windowController.command(value);else command(value);}};
})();
