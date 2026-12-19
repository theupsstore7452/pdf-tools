/* Browser-owned resources only. Workflow decisions, validation, forms, HTTP
   jobs, and production geometry belong to Elm/Rust. */
import { install } from './da-components.js';

export function connect(app) {
  install(document.getElementById('pdf-ui'));
  const send = event => app.ports.browserEvents.send(event);
  let artworkTrigger;
  const closeArtworkMenu = (restore = false) => {
    const menu = document.getElementById('artwork-context-menu');
    const wasOpen = menu?.matches(':popover-open');
    if (wasOpen) menu.hidePopover();
    if (restore && wasOpen) requestAnimationFrame(() => artworkTrigger?.isConnected && artworkTrigger.focus({preventScroll:true}));
  };
  const openArtworkMenu = (item, x, y) => {
    if (item.dataset.artworkDisabled === 'true') return;
    send({action:'artworkMenu', page:Number(item.dataset.artworkPage), index:Number(item.dataset.impressionIndex), x, y, trigger:item.id});
  };
  // HTTP status of a failed fetch, so Elm can choose the message and whether
  // Retry can help: 0 means the server was not reached, -1 an invalid response.
  const statusOf = error => error.status ?? (error instanceof TypeError ? 0 : -1);
  // Move focus to a rendered control. A target inside a collapsed disclosure
  // focuses that disclosure's summary instead of an invisible element.
  const focusTarget = ({id, selector}) => {
    let element = document.getElementById(id);
    if (element && selector) element = element.querySelector(selector) ?? element;
    if (!element) return;
    const collapsed = [...document.querySelectorAll('details:not([open])')].find(details => details.contains(element) && element !== details.querySelector(':scope > summary'));
    (collapsed?.querySelector(':scope > summary') ?? element).focus();
  };
  const focusLost = () => !document.activeElement || document.activeElement === document.body || !document.activeElement.isConnected;
  document.addEventListener('contextmenu', event => {
    const item = event.target.closest('.sheet-item');
    if (!item) return;
    event.preventDefault();
    const bounds = item.querySelector('.piece-hit-area').getBoundingClientRect();
    openArtworkMenu(item, event.clientX || bounds.x, event.clientY || bounds.y);
  });
  // The visible "Rotate page" button opens the same menu below itself; touch
  // browsers such as iOS Safari never fire contextmenu on a long press.
  document.addEventListener('click', event => {
    const button = event.target.closest('#artwork-options');
    if (!button || button.disabled) return;
    const bounds = button.getBoundingClientRect();
    openArtworkMenu(button, bounds.x, bounds.bottom + 4);
  });
  document.addEventListener('keydown', event => {
    const item = event.target.closest('.sheet-item');
    if (item && (['ContextMenu','Enter',' '].includes(event.key) || (event.shiftKey && event.key === 'F10'))) {
      event.preventDefault();
      const bounds = item.querySelector('.piece-hit-area').getBoundingClientRect();
      openArtworkMenu(item, bounds.x + bounds.width / 2, bounds.y + bounds.height / 2);
      return;
    }
    // Sheet pieces are one tab stop; arrow keys, Home and End move between
    // them in sheet order. Focusing a piece selects it.
    if (item && ['ArrowRight','ArrowDown','ArrowLeft','ArrowUp','Home','End'].includes(event.key) && !event.altKey && !event.ctrlKey && !event.metaKey) {
      const items = [...item.ownerSVGElement.querySelectorAll('.sheet-item')];
      const index = items.indexOf(item);
      const next = event.key === 'Home' ? 0 : event.key === 'End' ? items.length - 1
        : Math.max(0, Math.min(items.length - 1, index + (['ArrowRight','ArrowDown'].includes(event.key) ? 1 : -1)));
      event.preventDefault();
      items[next]?.focus();
      return;
    }
    const menu = event.target.closest('#artwork-context-menu');
    if (!menu) return;
    if (event.key === 'Escape') {
      event.preventDefault();
      closeArtworkMenu(true);
    } else if (event.key === 'Tab') {
      closeArtworkMenu();
      artworkTrigger?.focus({preventScroll:true});
    } else if (['ArrowDown','ArrowUp','Home','End'].includes(event.key)) {
      event.preventDefault();
      const items = [...menu.querySelectorAll('button:not(:disabled)')];
      const index = items.indexOf(document.activeElement);
      const next = event.key === 'Home' ? 0 : event.key === 'End' ? items.length - 1 : (index + (event.key === 'ArrowDown' ? 1 : -1) + items.length) % items.length;
      items[next]?.focus();
    }
  });
  document.addEventListener('toggle', event => {
    if (event.target.id === 'artwork-context-menu' && event.newState === 'closed') send({action:'closeArtworkMenu'});
  }, true);
  document.addEventListener('scroll', () => closeArtworkMenu(), true);
  window.addEventListener('resize', () => closeArtworkMenu());
  let workspaceFrame, workspaceAnimations = [], workspaceContent;
  const stopWorkspaceTransition = () => {
    cancelAnimationFrame(workspaceFrame);
    workspaceAnimations.forEach(animation => animation.cancel());
    workspaceAnimations = [];
    workspaceContent?.style.removeProperty('width');
    workspaceContent?.style.removeProperty('height');
    workspaceContent = undefined;
    const shell = document.querySelector('.elm-shell');
    shell?.removeAttribute('data-workspace-animating');
    shell?.style.removeProperty('--workspace-rows');
    shell?.style.removeProperty('--workspace-columns');
  };
  const animateWorkspace = () => {
    const shell = document.querySelector('.elm-shell');
    if (!shell) return;
    const wasGeneric = shell.classList.contains('generic-shell');
    // Capture the current visual bounds before Elm renders the new workflow.
    // This also lets a reversed transition continue from its current position.
    const frames = ['.app-header', '.ready-shell', '.ready-card'].map(selector => {
      const element = shell.querySelector(selector);
      return element && {element, bounds:element.getBoundingClientRect(), radius:getComputedStyle(element).borderRadius};
    }).filter(Boolean);
    const contents = ['.workspace-grid > .file-queue', '.tool-form-fields'].map(selector => {
      const element = shell.querySelector(selector);
      return element && {selector, height:element.getBoundingClientRect().height};
    }).filter(Boolean);
    stopWorkspaceTransition();
    if (matchMedia('(prefers-reduced-motion: reduce)').matches) return;
    workspaceFrame = requestAnimationFrame(() => {
      if (!shell.isConnected || shell.classList.contains('empty-shell')) return;
      const style = getComputedStyle(shell);
      const genericSwitch = wasGeneric && shell.classList.contains('generic-shell');
      const options = {duration:genericSwitch ? 220 : parseFloat(style.getPropertyValue('--workspace-duration')), easing:style.getPropertyValue('--workspace-easing').trim()};
      // Measure the settled layout before temporary animation alignment changes
      // the header's intrinsic width. Otherwise it shrinks too far, then jumps
      // back to its stretched width when the animation is removed.
      const targets = frames.filter(frame => frame.element.isConnected).map(frame => ({...frame, next:frame.element.getBoundingClientRect(), nextRadius:getComputedStyle(frame.element).borderRadius}));
      const card = targets.find(({element}) => element.matches('.ready-card'));
      // Keep incoming content at its settled width. Resizing its parent must
      // not wrap labels or squeeze the preview through intermediate layouts.
      workspaceContent = shell.querySelector('.ready-card > .workspace-grid, .ready-card > .gang-workspace');
      if (workspaceContent) {
        const bounds = workspaceContent.getBoundingClientRect();
        workspaceContent.style.width = `${bounds.width}px`;
        if (!genericSwitch) workspaceContent.style.height = `${bounds.height}px`;
      }
      // Keep the grid's final positions fixed while the child frames resize;
      // centering must not shift a second time during the return animation.
      shell.style.setProperty('--workspace-rows', style.gridTemplateRows);
      shell.style.setProperty('--workspace-columns', style.gridTemplateColumns);
      shell.setAttribute('data-workspace-animating', '');
      workspaceAnimations = targets.map(({element, bounds, radius, next, nextRadius}) => {
        const shape = {borderRadius:radius, height:`${bounds.height}px`};
        const settled = {borderRadius:nextRadius, height:`${next.height}px`};
        if (!element.matches('.ready-card')) {
          Object.assign(shape, {width:`${bounds.width}px`, transform:`translate(${bounds.x-next.x}px, ${bounds.y-next.y}px)`});
          Object.assign(settled, {width:`${next.width}px`, transform:'translate(0, 0)'});
        }
        return element.animate([shape, settled], options);
      });
      if (genericSwitch) {
        // In the vertical stack, animate the rows themselves so the divider
        // and download action travel with the changing card height.
        for (const {selector, height} of contents) {
          const element = shell.querySelector(selector);
          if (element) workspaceAnimations.push(element.animate([
            {height:`${height}px`},
            {height:`${element.getBoundingClientRect().height}px`}
          ], options));
        }
        const fields = shell.querySelector('.tool-form-fields');
        if (fields) workspaceAnimations.push(fields.animate([{opacity:0}, {opacity:1}], {duration:160, easing:'ease-out'}));
      } else if (workspaceContent && card) {
        // Returning to the compact stack keeps its action aligned with the
        // moving bottom edge. Impose reveals its setup and canvas together.
        const offset = shell.classList.contains('generic-shell') ? card.bounds.height - card.next.height : 12;
        workspaceAnimations.push(workspaceContent.animate([
          {transform:`translateY(${offset}px)`, opacity:0},
          {transform:'translateY(0)', opacity:1}
        ], options));
      }
      const current = workspaceAnimations;
      Promise.allSettled(current.map(animation => animation.finished)).then(() => {
        if (workspaceAnimations === current) stopWorkspaceTransition();
      });
    });
  };
  window.addEventListener('resize', stopWorkspaceTransition);
  matchMedia('(prefers-reduced-motion: reduce)').addEventListener('change', stopWorkspaceTransition);
  const cache = new Map();
  let protectedUrls = new Set(), previewController, downloadController, activeSource, identity = 0;
  let cacheBytes = 0;
  const revoke = key => {
    const asset = cache.get(key);
    URL.revokeObjectURL(asset.url);
    cacheBytes -= asset.bytes;
    cache.delete(key);
  };
  const evict = () => {
    for (const [key, asset] of cache) {
      if (cache.size <= 32 && cacheBytes <= 128 * 1024 * 1024) break;
      if (!protectedUrls.has(asset.url)) revoke(key);
    }
  };
  const clear = () => {
    previewController?.abort();
    protectedUrls.clear();
    for (const key of [...cache.keys()]) revoke(key);
  };
  const delay = (ms, signal) => new Promise((resolve, reject) => {
    const timer = setTimeout(resolve, ms);
    signal.addEventListener('abort', () => { clearTimeout(timer); reject(new DOMException('Cancelled', 'AbortError')); }, {once:true});
  });
  async function batch(source, pages, bleed, signal, namespace = 'gang-up/sources', settings) {
    let failure;
    for (let attempt = 0; attempt < 3; attempt++) {
      try {
        const response = await fetch(`${namespace}/${encodeURIComponent(source)}/previews`, {
          method:'POST', headers:{'Content-Type':'application/json'}, signal,
          body:JSON.stringify({pageNumbers:pages, sourceBleedOverride:bleed, ...settings})
        });
        if (!response.ok) {
          const message = await response.text();
          const error = new Error(message);
          error.status = response.status;
          error.permanent = response.status < 500 && response.status !== 429;
          throw error;
        }
        const buffer = await response.arrayBuffer();
        const bytes = new Uint8Array(buffer), view = new DataView(buffer);
        if (buffer.byteLength < 12 || new TextDecoder().decode(bytes.slice(0,8)) !== 'PDFPV001' || view.getUint32(8) !== pages.length) throw new Error('Invalid preview batch header.');
        const assets = [], seen = new Set();
        let offset = 12;
        for (let i = 0; i < pages.length; i++) {
          if (offset + 8 > bytes.length) throw new Error('Truncated preview header.');
          const page = view.getUint32(offset), length = view.getUint32(offset + 4);
          offset += 8;
          if (!pages.includes(page) || seen.has(page) || length < 8 || offset + length > bytes.length) throw new Error('Invalid preview page.');
          const png = bytes.slice(offset, offset + length);
          if (![137,80,78,71,13,10,26,10].every((n,j) => png[j] === n)) throw new Error('Invalid preview PNG.');
          assets.push({page, png}); seen.add(page); offset += length;
        }
        if (offset !== bytes.length) throw new Error('Unexpected preview bytes.');
        return assets;
      } catch (error) {
        if (signal.aborted || error.permanent) throw error;
        failure = error;
        if (attempt < 2) await delay(150 * (attempt + 1), signal);
      }
    }
    throw failure;
  }
  let yardSource, pageController, pageWorkspaceSource;
  const pageCache = new Map();
  const clearPageThumbnails = () => {
    pageController?.abort();
    for (const asset of pageCache.values()) URL.revokeObjectURL(asset.url);
    pageCache.clear();
  };
  async function pageThumbnails(command) {
    pageController?.abort();
    const controller = new AbortController();
    pageController = controller;
    const {source, pages, token, owned} = command;
    if (owned) pageWorkspaceSource = source;
    const keyFor = page => `${source}:${page}`;
    try {
      const missing = pages.filter(page => !pageCache.has(keyFor(page)));
      for (let i=0;i<missing.length;i+=4) {
        const assets = await batch(source,missing.slice(i,i+4),undefined,controller.signal,'pdf/workspaces');
        if (controller.signal.aborted) return;
        for (const {page,png} of assets) pageCache.set(keyFor(page),{url:URL.createObjectURL(new Blob([png],{type:'image/png'}))});
      }
      if (controller.signal.aborted) return;
      const urls = pages.map(page=>({page,url:pageCache.get(keyFor(page)).url}));
      for (const page of pages) {const key=keyFor(page),asset=pageCache.get(key);pageCache.delete(key);pageCache.set(key,asset);}
      send({action:'pageThumbnails',token,urls});
      while (pageCache.size>24) {const key=pageCache.keys().next().value;URL.revokeObjectURL(pageCache.get(key).url);pageCache.delete(key);}
    } catch(error) {
      if (!controller.signal.aborted) send({action:'pageThumbnailsError',token,status:statusOf(error),message:error.message});
    }
  }
  async function preview(command) {
    previewController?.abort();
    const controller = new AbortController();
    previewController = controller;
    const {token, source, pages, bleed} = command;
    const yard = command.action === 'yardPreview';
    const variant = yard ? JSON.stringify(command.settings) : bleed;
    const keyFor = page => `${source}:${variant ?? 'default'}:${page}`;
    try {
      const missing = pages.filter(page => !cache.has(keyFor(page)));
      if (yard && missing.length) await delay(150, controller.signal);
      // One scheduler per workspace, one request in flight, four pages maximum.
      for (let i = 0; i < missing.length; i += 4) {
        const assets = await batch(source, missing.slice(i,i+4), bleed, controller.signal, yard ? 'api/yard-sign/sources' : undefined, command.settings);
        if (controller.signal.aborted) return;
        for (const {page,png} of assets) {
          const key = keyFor(page), asset = {url:URL.createObjectURL(new Blob([png], {type:'image/png'})), bytes:png.length};
          if (cache.has(key)) revoke(key);
          cache.set(key,asset); cacheBytes += png.length;
        }
      }
      if (controller.signal.aborted) return;
      const urls = pages.map(page => ({page, url:cache.get(keyFor(page)).url}));
      for (const page of pages) { const key = keyFor(page), asset = cache.get(key); cache.delete(key); cache.set(key,asset); }
      if (yard) {
        protectedUrls = new Set([urls[0].url]);
        evict();
        send({action:'yardPreview',source,token,url:urls[0].url});
      } else send({action:'preview',token,urls});
    } catch(error) {
      if (!controller.signal.aborted) send({action:yard ? 'yardPreview' : 'previewError',source,token,error:true,status:statusOf(error),message:error.message});
      evict();
    }
  }
  async function download({url,filename,token}) {
    downloadController?.abort();
    const controller = new AbortController();
    downloadController = controller;
    try {
      const response = await fetch(url,{signal:controller.signal});
      if (!response.ok) throw Object.assign(new Error(await response.text()), {status:response.status});
      const blob = await response.blob();
      if (controller.signal.aborted || token !== identity) return;
      const objectUrl = URL.createObjectURL(blob);
      const link = document.createElement('a');
      link.href = objectUrl; link.download = filename; document.body.append(link); link.click(); link.remove();
      setTimeout(() => URL.revokeObjectURL(objectUrl), 60000);
      send({action:'downloadDone',token,filename});
      if (/^jobs\/[^/]+\/download$/.test(url)) void fetch(url.replace('/download',''), {method:'DELETE'}).catch(() => {});
    } catch(error) { if (!controller.signal.aborted && token === identity) send({action:'downloadError',token,status:statusOf(error),message:error.message}); }
  }
  app.ports.resources.subscribe(command => {
    switch(command.action) {
      case 'workspaceTransition': animateWorkspace(); break;
      case 'artworkMenu':
        requestAnimationFrame(() => {
          const menu = document.getElementById('artwork-context-menu');
          artworkTrigger = document.getElementById(command.trigger);
          if (!menu || !artworkTrigger || artworkTrigger.dataset.artworkDisabled === 'true') return;
          menu.showPopover();
          const bounds = menu.getBoundingClientRect();
          menu.style.left = `${Math.max(8,Math.min(command.x,innerWidth-bounds.width-8))}px`;
          menu.style.top = `${Math.max(8,Math.min(command.y,innerHeight-bounds.height-8))}px`;
          menu.querySelector('button:not(:disabled)')?.focus({preventScroll:true});
        });
        break;
      case 'closeArtworkMenu': closeArtworkMenu(true); break;
      case 'identity': identity = command.token; downloadController?.abort(); break;
      case 'pageThumbnails': void pageThumbnails(command); break;
      case 'clearPageThumbnails': clearPageThumbnails(); break;
      case 'yardSource': yardSource = command.id; break;
      case 'resetYardProof': clear(); yardSource = undefined; break;
      case 'yardPreview':
      case 'preview': void preview(command); break;
      case 'cancelPreview': previewController?.abort(); break;
      case 'commitPreview':
        protectedUrls = new Set(command.urls);
        for (const [key,asset] of cache) if (!key.startsWith(command.source+':') && !protectedUrls.has(asset.url)) revoke(key);
        evict(); break;
      case 'clearPreviews': clear(); activeSource = undefined; break;
      case 'source': activeSource = command.id; break;
      case 'download': void download(command); break;
      case 'theme':
        document.documentElement.dataset.theme = command.value;
        // Keep the raw preference readable by the startup loader and older builds.
        try { localStorage.setItem('pdf-tools-theme', command.value); }
        catch (_) { send({action:'themeStorageError'}); }
        break;
      case 'focus': requestAnimationFrame(() => focusTarget(command)); break;
      // After busy work, return focus only if the focused control went away.
      case 'restoreFocus': requestAnimationFrame(() => { if (focusLost()) focusTarget(command); }); break;
      case 'dialog':
      case 'closeDialog':
        // Da.Dialog's adapter owns modality and focus restoration.
        break;
    }
  });
  const visible = () => { if (document.visibilityState === 'visible') send({action:'visible'}); };
  document.addEventListener('visibilitychange',visible);
  // FileList is not a JSON array; keep File objects native and adapt only the
  // browser event payload for Elm's File.decoder.
  document.addEventListener('drop',event => {
    const files = Array.from(event.dataTransfer?.files || []);
    if (!files.length) return;
    event.preventDefault(); event.stopPropagation();
    document.querySelector('.elm-shell')?.dispatchEvent(new CustomEvent('elm-files',{detail:files,bubbles:true}));
  },true);
  window.addEventListener('pagehide',() => {
    clearPageThumbnails();
    if (yardSource) void fetch(`gang-up/sources/${encodeURIComponent(yardSource)}`,{method:'DELETE',keepalive:true});
    if (pageWorkspaceSource) void fetch(`gang-up/sources/${encodeURIComponent(pageWorkspaceSource)}`,{method:'DELETE',keepalive:true});
    downloadController?.abort();
    clear();
    if (activeSource) void fetch(`gang-up/sources/${encodeURIComponent(activeSource)}`,{method:'DELETE',keepalive:true});
  });
  // pagehide released the server sources and revoked preview URLs above, so a
  // page restored from the back/forward cache must start again.
  window.addEventListener('pageshow',event => { if (event.persisted) location.reload(); });
}
