import { pairDevices } from './pairing.js';
import { addedFolders, folderLevel, folderTrail, sharedFolders } from './folders.js';
import { homePicker, deliveryList } from './home.js';
import { api, escape as esc, time, duration, tone, initials } from './api.js';
import { Player } from './player.js';
import { Podcasts } from './podcasts.js';
import { Glass } from './glass.js';
import { TranscriptDrawer } from './transcript.js';
import {
  editMetadataDialog, shelfDialog, bookmarkDialog, fillTimeDialog, shortcutsDialog,
  renderInbox, renderBookmarksView, renderSeriesGroups, renderSearchResults,
} from './curation.js';

const $ = id => document.getElementById(id);
let initialView = true;
let library = { items: [], peers: [], queue: { items: [] }, shelves: [], bookmarks: [] };
let view = localStorage.getItem('hopper-view') === 'folders' ? 'folders' : 'all';
let selectedShelf = '';
let folder = localStorage.getItem('hopper-folder') || '';
let smartFilter = 'all';
let sortBy = localStorage.getItem('hopper-sort') || 'folder';
let groupSeries = localStorage.getItem('hopper-group') === '1';
let spoilerSafe = localStorage.getItem('hopper-spoiler-safe') === '1';
let query = '';
let deepSearchResult = null;
let searchTimer, toastTimer, sseSource, sseDebounce, fallbackTimer;
let pageSize = 100, queuePage = 100;

const transcript = new TranscriptDrawer({
  onSeek: seconds => player.seek(seconds),
  onBookmark: (seconds, quote) => {
    const item = player.items.get(player.current);
    if (item) bookmarkDialog(item, seconds, quote, { dialog, toast, load });
  },
});

const player = new Player(renderQueue, message => toast(message, true), {
  onTimeUpdate: seconds => transcript.syncTime(seconds),
  onItemChange: item => { transcript.load(item?.id || null); },
});

const podcasts = new Podcasts({ dialog, toast, load, player });
const refreshAddedFolders = addedFolders($('added-folder-rows'), dialog, toast, load);
const glass = new Glass();
$('appearance').onclick = () => glass.settings(dialog);
$('shortcuts-btn').onclick = () => shortcutsDialog(dialog);

const names = {
  all: ['In the hopper', 'A home for everything you want to hear. And see.', 'All media'],
  inbox: ['Fresh in the hopper', 'New episodes and recently added audio, ready for triage.', 'Inbox'],
  continue: ['Pick up the thread', 'Right where you left off. Wherever you are.', 'Continue listening'],
  audiobook: ['Another chapter', 'Long stories. A little time for yourself.', 'Audiobooks'],
  audio: ['Good company', 'The voices, sounds, and songs you keep coming back to.', 'Audio'],
  video: ['Worth a watch', 'A little something for the bigger picture.', 'Video'],
  folders: ['Folders', '', 'Folders'],
  bookmarks: ['Marked moments', 'Your saved timestamps, notes, and transcript quotes.', 'Bookmarks'],
};

function toast(message, error = false) {
  clearTimeout(toastTimer);
  $('toast').textContent = message;
  $('toast').classList.toggle('error', error);
  $('toast').hidden = false;
  toastTimer = setTimeout(() => { $('toast').hidden = true; }, error ? 10000 : 4500);
}

function itemCoverUrl(item) {
  const epCover = player.episodeArt?.get(item.id)?.cover;
  if (epCover && /^https?:\/\//i.test(epCover)) return epCover;
  if (item.has_artwork && library.artwork_token) {
    return `artwork/${item.id}?grant=${encodeURIComponent(library.artwork_token)}`;
  }
  return '';
}

function art(item, extra = '') {
  const src = itemCoverUrl(item);
  const badge = item.kind === 'video' ? '▶' : item.kind === 'audiobook' ? '▥' : item.kind === 'podcast' ? '◉' : '♫';
  return `<div class="art ${tone(item.id)} ${extra}" aria-hidden="true">${esc(initials(item))}${src ? `<img src="${esc(src)}" alt="" loading="lazy" referrerpolicy="no-referrer">` : ''}<span>${badge}</span></div>`;
}

function locationLabel(item) {
  return item.sources.some(s => s.local && s.online) ? 'On this device' : item.sources.filter(s => s.online).map(s => s.name).join(', ') || 'Source offline';
}

function matchesSmart(item) {
  const pos = item.progress?.position || 0;
  const done = Boolean(item.progress?.completed);
  if (smartFilter === 'archived') return Boolean(item.archived);
  if (item.archived) return false;
  if (smartFilter === 'unplayed') return !done && pos === 0;
  if (smartFilter === 'in_progress') return !done && pos > 0;
  if (smartFilter === 'local') return item.sources.some(s => s.local && s.online);
  if (smartFilter === 'quick') return !done && item.duration > 0 && item.duration <= 1500;
  if (smartFilter === 'finished') return done;
  return true;
}

function isHiddenItem(item) {
  const name = String(item.filename || '');
  const dir = String(item.folder || '');
  return name.startsWith('.') || dir.split('/').some(seg => seg.startsWith('.'));
}

function itemCreatedAt(item) {
  return item.file_created_at || item.added_at || 0;
}

function sortItems(list) {
  return [...list].sort((a, b) => {
    if (sortBy === 'created_desc') return itemCreatedAt(b) - itemCreatedAt(a) || a.title.localeCompare(b.title, undefined, { numeric: true });
    if (sortBy === 'created_asc') return (itemCreatedAt(a) || Infinity) - (itemCreatedAt(b) || Infinity) || a.title.localeCompare(b.title, undefined, { numeric: true });
    if (sortBy === 'recent') return (b.added_at || 0) - (a.added_at || 0) || a.title.localeCompare(b.title, undefined, { numeric: true });
    if (sortBy === 'title') return a.title.localeCompare(b.title, undefined, { numeric: true });
    if (sortBy === 'short') return (a.duration || Infinity) - (b.duration || Infinity);
    if (sortBy === 'long') return (b.duration || 0) - (a.duration || 0);
    if (sortBy === 'played') return (b.progress?.updated_at || 0) - (a.progress?.updated_at || 0);
    return a.folder.localeCompare(b.folder, undefined, { numeric: true }) || a.title.localeCompare(b.title, undefined, { numeric: true });
  });
}

function filtered() {
  const shelf = view === 'shelf' ? (library.shelves || []).find(s => s.id === selectedShelf) : null;
  const shelfSet = shelf ? new Set(shelf.item_ids) : null;
  const q = query.trim();
  const base = library.items.filter(item => {
    if (isHiddenItem(item)) return false;
    if (shelfSet && !shelfSet.has(item.id)) return false;
    if (view === 'continue') {
      if (item.archived || !(item.progress?.position > 0 && !item.progress.completed)) return false;
    } else if (['audiobook', 'audio', 'video'].includes(view)) {
      if (item.kind !== view) return false;
    }
    if (view !== 'folders' && view !== 'continue' && !matchesSmart(item)) return false;
    if (view === 'folders' && folder && item.folder !== folder && !item.folder.startsWith(folder + '/')) return false;
    if (!q) return true;
    return [item.title, item.creator, item.album, item.series, item.folder, item.filename, ...(item.tags || [])]
      .some(s => String(s || '').toLowerCase().includes(q));
  });
  return sortItems(base);
}

function inboxCount() {
  const itemsById = new Map(library.items.map(i => [i.id, i]));
  const episodeIds = new Set();
  let count = 0;
  for (const ep of library.podcasts?.episodes || []) {
    if (ep.original_id) episodeIds.add(ep.original_id);
    if (ep.cleaned_id) episodeIds.add(ep.cleaned_id);
    const item = itemsById.get(ep.cleaned_id || ep.original_id);
    if (!item?.progress?.completed && !item?.archived) count++;
  }
  for (const item of library.items) {
    if (!episodeIds.has(item.id) && !item.archived && !item.progress?.completed) count++;
  }
  return count;
}

function connectEvents() {
  if (!library.events_token || sseSource || typeof EventSource === 'undefined') return;
  try {
    const source = new EventSource(`events?grant=${encodeURIComponent(library.events_token)}`);
    sseSource = source;
    source.addEventListener('change', () => {
      clearTimeout(sseDebounce);
      sseDebounce = setTimeout(() => {
        if (document.activeElement?.closest('#collection input, #collection textarea, #collection select')) return;
        load(false);
      }, 250);
    });
    source.onerror = () => {
      source.close();
      sseSource = null;
      scheduleFallbackPoll();
    };
  } catch {
    scheduleFallbackPoll();
  }
}

function scheduleFallbackPoll() {
  if (fallbackTimer) return;
  fallbackTimer = setInterval(() => {
    if (!sseSource && !document.hidden) load(false);
  }, 60000);
}

async function runDeepSearch() {
  const q = query.trim();
  if (q.length < 2) {
    deepSearchResult = null;
    $('deep-search').hidden = true;
    $('deep-search').innerHTML = '';
    return;
  }
  try {
    const res = await api('search', {
      query: q,
      spoiler_safe: spoilerSafe,
      kind: ['audiobook', 'audio', 'video'].includes(view) ? view : null,
      shelf_id: view === 'shelf' ? selectedShelf : null,
      limit: 20,
    });
    if (q !== query.trim()) return;
    deepSearchResult = res && Array.isArray(res.hits) ? res : null;
    const html = renderSearchResults(deepSearchResult, { spoilerSafe });
    $('deep-search').innerHTML = html;
    $('deep-search').hidden = !html;
  } catch {
    deepSearchResult = null;
    $('deep-search').hidden = true;
  }
}

async function load(sync = false) {
  try {
    library = await api(sync ? 'refresh' : 'library', sync ? {} : undefined);
    if (initialView && library.items.length) {
      if (!localStorage.getItem('hopper-view') && library.items.length > 100 && library.items.some(i => i.folder)) view = 'folders';
      initialView = false;
    }
    player.update(library);
    connectEvents();
    if (!library.events_token) scheduleFallbackPoll();
    render();
  } catch (e) { toast(e.message, true); }
  if (view === 'folders') await refreshAddedFolders();
}

function renderShelvesNav() {
  const shelves = library.shelves || [];
  $('shelf-list').innerHTML = shelves.length ? shelves.map(s => `
    <button data-shelf="${esc(s.id)}" class="nav-item ${view === 'shelf' && selectedShelf === s.id ? 'active' : ''}">
      <span>◈</span> ${esc(s.name)} <b>${s.item_ids.length}</b>
    </button>`).join('') : '<p class="shelf-empty">Create a shelf for moods, trips, or series.</p>';
}

function render() {
  podcasts.library = library;
  $('device-name').textContent = library.device?.name || 'This device';
  $('library-count').textContent = library.items.filter(i => !i.archived).length;
  $('inbox-count').textContent = inboxCount();
  $('bookmarks-count').textContent = (library.bookmarks || []).length;
  $('device-count').textContent = library.peers.length + 1;
  $('device-summary').innerHTML = library.peers.slice(0, 4).map(p => `<div><i class="${p.online ? 'live-dot' : 'offline-dot'}"></i><span>${esc(p.name)}</span><small>${p.online ? 'Online' : 'Offline'}</small></div>`).join('') || '<p>Your other devices belong here.</p>';
  $('connection-status').textContent = `${library.peers.filter(p => p.online).length + 1} DEVICE${library.peers.filter(p => p.online).length ? 'S' : ''} ONLINE · YOURS ALWAYS`;
  renderShelvesNav();

  const activeShelf = view === 'shelf' ? (library.shelves || []).find(s => s.id === selectedShelf) : null;
  if (view === 'shelf' && !activeShelf) view = 'all';

  const [title, description, crumb] = view === 'podcasts'
    ? ['Good company', 'Your shows. Your listening ritual.', 'Podcasts']
    : view === 'shelf'
      ? [activeShelf.name, activeShelf.description || 'A curated shelf synced across your devices.', `Shelf / ${activeShelf.name}`]
      : (names[view] || names.all);

  const folderView = view === 'folders';
  if (folderView && folder && !library.items.some(i => i.folder === folder || i.folder.startsWith(folder + '/'))) {
    folder = ''; localStorage.removeItem('hopper-folder');
  }

  document.querySelector('.intro').classList.toggle('browsing-folders', folderView);
  $('edit-shelf-btn').hidden = view !== 'shelf';
  $('play-all').textContent = folderView && folder ? '▶ Play folder' : '▶ Play all';
  $('view-title').innerHTML = `${esc(folderView && folder ? folder.split('/').at(-1) : title)}<span>.</span>`;
  $('view-description').textContent = description;
  $('crumb').textContent = crumb;

  document.querySelectorAll('[data-view]').forEach(el => el.classList.toggle('active', el.dataset.view === view));
  $('added-folders').hidden = !folderView || Boolean(folder);

  const isCollectionView = !['podcasts', 'inbox', 'bookmarks'].includes(view);
  $('play-all').hidden = !isCollectionView;
  $('sort-select').hidden = !isCollectionView;
  $('sort-select').value = sortBy;
  $('group-toggle').hidden = !isCollectionView || folderView;
  $('group-toggle').classList.toggle('active', groupSeries);
  $('group-toggle').setAttribute('aria-pressed', String(groupSeries));
  $('filter-bar').hidden = !isCollectionView;
  $('filter-chips').hidden = !isCollectionView || folderView || view === 'continue';
  document.querySelectorAll('#filter-bar [data-smart]').forEach(el => el.classList.toggle('active', el.dataset.smart === smartFilter));
  $('spoiler-toggle').hidden = query.trim().length < 2;
  $('spoiler-toggle').classList.toggle('active', spoilerSafe);
  $('spoiler-toggle').setAttribute('aria-pressed', String(spoilerSafe));

  if (view === 'podcasts') {
    $('continue-card').hidden = true;
    $('deep-search').hidden = true;
    podcasts.render(library, query);
    renderQueue();
    return;
  }

  if (view === 'inbox') {
    $('continue-card').hidden = true;
    $('folder-list').hidden = true;
    $('section-label').innerHTML = `Inbox <span>${inboxCount()} unplayed</span>`;
    $('collection').innerHTML = renderInbox(library, query, { artHtml: art });
    wireArtFallbacks($('collection'));
    renderQueue();
    return;
  }

  if (view === 'bookmarks') {
    $('continue-card').hidden = true;
    $('folder-list').hidden = true;
    $('section-label').innerHTML = `Bookmarks <span>${(library.bookmarks || []).length} saved</span>`;
    $('collection').innerHTML = renderBookmarksView(library, query, { artHtml: art });
    wireArtFallbacks($('collection'));
    renderQueue();
    return;
  }

  const resume = library.items
    .filter(i => !i.archived && i.progress?.position > 0 && !i.progress.completed)
    .sort((a, b) => (b.progress.updated_at || 0) - (a.progress.updated_at || 0))[0];
  $('continue-card').hidden = !resume || view !== 'all' || Boolean(query) || smartFilter !== 'all';
  if (resume) {
    $('continue-card').innerHTML = `${art(resume, 'hero-art')}<div class="continue-copy"><div class="eyebrow">RIGHT WHERE YOU LEFT OFF</div><h2>${esc(resume.title)}</h2><p>${esc(resume.creator || resume.series || resume.folder || 'Your collection')} <span>·</span> ${time(resume.progress.position)} in${resume.duration ? ` · ${time(Math.max(0, resume.duration - resume.progress.position))} left` : ''}</p><progress max="${resume.duration || 1}" value="${resume.progress.position}"></progress></div><button class="round-play" data-play="${resume.id}" aria-label="Resume ${esc(resume.title)}">▶</button>`;
    wireArtFallbacks($('continue-card'));
  }

  const matches = filtered();
  const level = view === 'folders' ? folderLevel(matches, folder) : null;
  const visible = level && !query ? level.files : matches;
  const items = visible.slice(0, pageSize);
  $('section-label').innerHTML = `${view === 'folders' ? 'Folders' : view === 'shelf' ? esc(activeShelf.name) : 'Your collection'} <span>${matches.length} item${matches.length === 1 ? '' : 's'}</span>`;
  $('play-all').disabled = !matches.length;
  $('folder-list').hidden = view !== 'folders';
  if (level) {
    $('folder-list').innerHTML = folderTrail(folder) +
      (!query ? '<div class="folder-children">' + level.children.map(child => `<button class="secondary" data-folder="${esc(child.path)}"><span>▱</span> ${esc(child.name)} <small>${child.count}</small> ›</button>`).join('') + '</div>' : '');
  }

  if (!items.length) {
    $('collection').innerHTML = !library.items.length
      ? `<div class="empty-state"><div class="empty-illustration"><div class="record"></div><div class="book">h.</div><div class="hopper-bin">↓</div></div><h2>Good things go in here.</h2><p>Drop in a few favorite tracks, a long audiobook,<br>or the next episode you can’t wait to hear.</p><button class="primary" data-add>＋ Add your first files</button><small>MP3, M4B, FLAC, WAV, MP4 &amp; more</small><button class="text-button" data-pair>Already have a hopper? Pair a device ↗</button></div>`
      : '<div class="empty-filter"><span>⌕</span><h2>A little quiet in here.</h2><p>Try a different filter, shelf, or search.</p></div>';
  } else if (groupSeries && !folderView) {
    $('collection').innerHTML = renderSeriesGroups(matches, { artHtml: art });
  } else {
    $('collection').innerHTML = `<div class="list-heading"><span>IN YOUR COLLECTION</span><span>AVAILABLE FROM</span><span>LENGTH</span><span></span></div><div class="media-list">` + items.map(item => {
      const done = Boolean(item.progress?.completed);
      const tags = (item.tags || []).slice(0, 3).map(t => `<span class="tag-pill">#${esc(t)}</span>`).join('');
      const createdTs = itemCreatedAt(item);
      const dateStr = (sortBy === 'created_desc' || sortBy === 'created_asc') && createdTs > 0
        ? ` · ${new Date(createdTs * 1000).toLocaleDateString()}`
        : '';
      const metaBadges = [
        done ? '<span class="pill done-pill">✓ Played</span>' : '',
        item.has_transcript ? '<span class="pill muted-pill" title="Transcript available">≡</span>' : '',
        item.bookmark_count ? `<span class="pill muted-pill" title="${item.bookmark_count} bookmark(s)">☆ ${item.bookmark_count}</span>` : '',
      ].filter(Boolean).join('');
      return `<article class="media-row ${player.current === item.id ? 'current' : ''} ${done ? 'is-done' : ''}">
        <button class="media-main" data-play="${item.id}" aria-label="Play ${esc(item.title)}">
          ${art(item)}
          <div class="media-copy">
            <strong>${esc(item.title)}</strong>
            <small>${esc(item.creator || item.series || item.album || item.folder || item.filename)}${esc(dateStr)} ${metaBadges} ${tags}</small>
            ${item.progress?.position && !done ? `<progress max="${item.duration || item.progress.duration || item.progress.position}" value="${item.progress.position}"></progress>` : ''}
          </div>
        </button>
        <div class="source-label"><i class="${item.sources.some(s => s.online) ? 'live-dot' : 'offline-dot'}"></i>${esc(locationLabel(item))}</div>
        <span class="length">${item.duration ? time(item.duration) : '—'}</span>
        <div class="row-actions">
          <button class="icon-button" data-play-next="${item.id}" title="Play next" aria-label="Play ${esc(item.title)} next">↳</button>
          <button class="icon-button" data-enqueue="${item.id}" title="Add to queue" aria-label="Queue ${esc(item.title)}">＋</button>
          <button class="icon-button" data-detail="${item.id}" title="Details, edit &amp; chapters" aria-label="Details for ${esc(item.title)}">···</button>
        </div>
      </article>`;
    }).join('') + '</div>';
  }
  if (!items.length && level?.children.length && !query) $('collection').innerHTML = '';
  if (!groupSeries && visible.length > pageSize) $('collection').insertAdjacentHTML('beforeend', '<button class="secondary" data-more>Show more</button>');
  wireArtFallbacks($('collection'));
  renderQueue();
}

function wireArtFallbacks(root) {
  for (const img of root.querySelectorAll('.art img')) img.onerror = () => img.remove();
}

let dragQueueIndex = null;
function renderQueue() {
  $('queue-count').textContent = player.queue.length;
  $('clear-queue').disabled = !player.queue.length;
  const totalSec = player.queue.reduce((sum, id) => {
    const it = player.items.get(id);
    if (!it?.duration) return sum;
    const pos = it.progress && !it.progress.completed ? it.progress.position : 0;
    return sum + Math.max(0, it.duration - pos);
  }, 0);
  $('queue-subtitle').textContent = player.queue.length
    ? `${duration(totalSec)} remaining · drag items to reorder`
    : 'Settle in. We’ll keep things moving.';

  $('queue').innerHTML = player.queue.slice(0, queuePage).map((id, index) => {
    const item = player.items.get(id); if (!item) return '';
    return `<div class="queue-item ${id === player.current ? 'current' : ''}" draggable="true" data-queue-idx="${index}">
      <div class="queue-index">${id === player.current ? '♫' : String(index + 1).padStart(2, '0')}</div>
      <button data-play="${id}" class="queue-track">${art(item)}<div><strong>${esc(item.title)}</strong><small>${duration(item.duration)}</small></div></button>
      <div class="queue-actions">
        <button class="icon-button" data-up="${id}" title="Move earlier" aria-label="Move ${esc(item.title)} earlier">↑</button>
        <button class="icon-button" data-remove="${id}" title="Remove" aria-label="Remove ${esc(item.title)}">×</button>
      </div>
    </div>`;
  }).join('') || '<div class="queue-empty"><span>☷</span><h3>A little room for more.</h3><p>Add something with ＋ or try <strong>⏱ Fill time</strong><br>to auto-pack your walk.</p></div>';
  if (player.queue.length > queuePage) $('queue').insertAdjacentHTML('beforeend', '<button class="text-button" data-queue-more>Show more queued items</button>');
  wireArtFallbacks($('queue'));
}

$('queue').addEventListener('dragstart', e => {
  const row = e.target.closest('.queue-item');
  if (!row) return;
  dragQueueIndex = Number(row.dataset.queueIdx);
  row.classList.add('dragging');
});
$('queue').addEventListener('dragover', e => {
  if (dragQueueIndex === null) return;
  const row = e.target.closest('.queue-item');
  if (!row) return;
  e.preventDefault();
  row.classList.add('drag-over');
});
$('queue').addEventListener('dragleave', e => {
  e.target.closest('.queue-item')?.classList.remove('drag-over');
});
$('queue').addEventListener('drop', e => {
  if (dragQueueIndex === null) return;
  e.preventDefault();
  const row = e.target.closest('.queue-item');
  const targetIdx = row ? Number(row.dataset.queueIdx) : null;
  document.querySelectorAll('.queue-item.dragging,.queue-item.drag-over').forEach(el => el.classList.remove('dragging', 'drag-over'));
  if (targetIdx !== null && targetIdx !== dragQueueIndex) player.reorder(dragQueueIndex, targetIdx);
  dragQueueIndex = null;
});
$('queue').addEventListener('dragend', () => {
  dragQueueIndex = null;
  document.querySelectorAll('.queue-item.dragging,.queue-item.drag-over').forEach(el => el.classList.remove('dragging', 'drag-over'));
});

function dialog(title, body) {
  $('dialog-title').textContent = title;
  $('dialog-body').innerHTML = body;
  if (!$('dialog').open) $('dialog').showModal();
}

async function addDialog() {
  let can_choose;
  try { ({ can_choose } = await api('folders')); }
  catch (error) { toast(error.message, true); return; }
  dialog('Put something in the hopper', `<p class="dialog-lead">Choose how to add your media.</p><button data-shared-folders class="import-choice"><span>▱</span><div><strong>Share a desktop folder</strong><small>Stream its media in place from paired devices</small></div>↗</button><button id="choose-files" class="import-choice"><span>♫</span><div><strong>Choose media files</strong><small>Copy audio, audiobooks, or video into Hopper</small></div>↗</button><button id="choose-folder" class="import-choice"><span>▱</span><div><strong>Copy a folder into Hopper</strong><small>Import its media and subfolders once</small></div>↗</button><details><summary>Or reference a folder on this desktop</summary><p class="hint">With this desktop as Home, files stay where they are. With a remote Home, Hopper makes a copy to send.</p><form id="import-path"><input name="path" placeholder="Full path to a file or folder" required><button class="primary">Add folder</button></form></details>`);
  $('choose-files').onclick = () => $('file-input').click();
  $('choose-folder').onclick = async event => {
    if (!can_choose) { $('folder-input').click(); return; }
    const button = event.currentTarget;
    button.disabled = true;
    try { const report = await api('import/folder', {}); if (report) imported(report, report.folder); }
    catch (error) { toast(error.message, true); }
    finally { button.disabled = false; }
  };
  const podcastButton = document.createElement('button');
  podcastButton.className = 'import-choice';
  podcastButton.textContent = '◉ Subscribe to a podcast ↗';
  podcastButton.onclick = () => { view = 'podcasts'; render(); podcasts.subscribe(); };
  $('dialog-body').prepend(podcastButton);
  $('import-path').onsubmit = async e => {
    e.preventDefault();
    const button = e.target.querySelector('button');
    button.disabled = true; button.textContent = 'Reading your collection…';
    try { const r = await api('import', { paths: [new FormData(e.target).get('path')] }); imported(r); }
    catch (e) { toast(e.message, true); }
    finally { button.disabled = false; button.textContent = 'Add folder'; }
  };
}

function sleepTimerDialog() {
  const options = [
    ['off', 'Off'],
    ['15', '15 minutes'],
    ['30', '30 minutes'],
    ['45', '45 minutes'],
    ['60', '60 minutes'],
    ['chapter', 'End of current chapter'],
    ['track', 'End of current item'],
  ];
  dialog('Sleep timer', `<p class="dialog-lead">Hopper will gently pause playback when the timer finishes.</p>
    <div class="sleep-grid">${options.map(([val, label]) =>
      `<button class="${player.sleepMode === val ? 'primary' : 'secondary'}" data-sleep-choice="${val}">${esc(label)}</button>`).join('')}</div>`);
}

function browseFolder(path) {
  view = 'folders'; folder = path; pageSize = 100; initialView = false; query = ''; $('search').value = '';
  localStorage.setItem('hopper-view', view); localStorage.setItem('hopper-folder', folder);
}

function imported(report, path) {
  if (path != null) browseFolder(path);
  $('dialog').close();
  toast(`${report.added} item${report.added === 1 ? '' : 's'} added${report.skipped ? ` · ${report.skipped} other files skipped` : ''}${report.errors.length ? ` · ${report.errors[0]}` : ''}`, report.errors.length > 0);
  load();
}

async function upload(files) {
  if (!files.length) return;
  const body = new FormData();
  for (const file of files) body.append('files', file, file.webkitRelativePath || file.name);
  toast(`Putting ${files.length} file${files.length === 1 ? '' : 's'} in the hopper…`); clearTimeout(toastTimer);
  try { imported(await api('upload', body), files[0]?.webkitRelativePath?.split('/')[0] || undefined); }
  catch (e) { toast(e.message, true); }
}

function pairDialog() { pairDevices(dialog, toast, load); }
function openSharedFolders() { sharedFolders(dialog, toast, load, path => { browseFolder(path); $('dialog').close(); render(); }).catch(error => toast(error.message, true)); }

function devicesDialog() {
  dialog('Your devices', homePicker(library) + deliveryList(library) + `<p class="dialog-lead">One collection, wherever you put it.</p><div class="device-card"><span class="live-dot"></span><div><strong>${esc(library.device?.name)}</strong><small>This device</small></div></div>` + library.peers.map(p => `<div class="device-card"><span class="${p.online ? 'live-dot' : 'offline-dot'}"></span><div><strong>${esc(p.name)}</strong><small>${p.online ? 'Connected' : esc(p.error || 'Not connected yet')}</small></div><button class="text-button" data-unpair="${p.id}">Unpair</button></div>`).join('') + '<button class="primary" data-pair>＋ Pair a device</button><p class="hint">Keep a desktop running to stream from it. Download a copy to listen when it is offline.</p>');
  document.getElementById('home-device').onchange = async event => { try { await api('home', { device_id: event.target.value }); await load(); toast('Home desktop saved'); } catch (e) { toast(e.message, true); } };
}

function detail(id) {
  const item = library.items.find(i => i.id === id); if (!item) return;
  const chapters = ((player.current === id && player.extraChapters) || item.chapters).filter(c => !c.hidden);
  const itemBookmarks = (library.bookmarks || []).filter(b => b.item_id === id);
  const completed = Boolean(item.progress?.completed);
  const tagsHtml = (item.tags || []).length ? `<div class="detail-tags">${item.tags.map(t => `<span class="tag-pill">#${esc(t)}</span>`).join('')}</div>` : '';
  dialog(item.title, `
    <div class="detail-hero">${art(item)}<div><strong>${esc(item.creator || item.kind)}</strong><p>${esc([item.series, item.album, item.folder || item.filename].filter(Boolean).join(' · '))}</p><small>${duration(item.duration)} · ${(item.bytes / 1024 / 1024).toFixed(1)} MB</small>${tagsHtml}</div></div>
    <div class="detail-actions">
      <button class="primary" data-play="${id}">▶ Play</button>
      <button class="secondary" data-play-next="${id}">↳ Play next</button>
      <button class="secondary" data-enqueue="${id}">＋ Queue</button>
      <button class="secondary" data-edit-meta="${id}">✎ Edit details</button>
      <button class="secondary" data-mark-done="${id}">${completed ? '↺ Mark unplayed' : '✓ Mark finished'}</button>
      ${item.sources.some(s => s.local && s.online) ? '<span class="local-badge">✓ On this device</span>' : `<button class="secondary" data-keep="${id}">↓ Keep on this device</button>`}
    </div>
    <div class="eyebrow">AVAILABLE FROM</div>
    <p>${item.sources.map(s => `${esc(s.name)}${s.local ? ' (this device)' : ''}${s.online ? '' : ' · offline'}`).join('<br>')}</p>
    ${itemBookmarks.length ? '<div class="eyebrow">BOOKMARKS</div><div class="chapters">' + itemBookmarks.map(b => `<button data-jump-item="${id}" data-jump-time="${b.position}"><span>☆ ${esc(b.note || b.quote || 'Saved moment')}</span><small>${time(b.position)}</small></button>`).join('') + '</div>' : ''}
    ${chapters.length ? '<div class="eyebrow">CHAPTERS</div><div class="chapters">' + chapters.map(c => `<button data-chapter="${c.start}" data-item="${id}"><span>${esc(c.title)}</span><small>${time(c.start)}</small></button>`).join('') + '</div>' : '<p class="hint">No embedded chapters were found. Desktop chapter extraction uses ffprobe when available.</p>'}`);
  wireArtFallbacks($('dialog-body'));
}

document.addEventListener('click', async e => {
  const target = e.target.closest('button'); if (!target) return;
  const d = target.dataset;
  try { await podcasts.click(target); } catch (error) { toast(error.message, true); }
  if (d.deliveryRetry) { try { await api(`deliveries/${d.deliveryRetry}/retry`, {}); await load(); toast('Queued to retry'); } catch (e) { toast(e.message, true); } }
  if (d.playSeries) {
    const ids = d.playSeries.split(',').filter(Boolean);
    const list = ids.map(id => player.items.get(id)).filter(Boolean);
    if (list.length) player.playAll(list, d.playStart || list[0].id);
  }
  if (d.play && view === 'folders' && target.closest('#collection')) player.playAll(filtered(), d.play);
  else if (d.play) player.play(d.play);
  if (d.playNext) { player.playNext(d.playNext); toast('Playing next'); }
  if (d.enqueue) { player.enqueue(d.enqueue); toast('Added to your queue'); }
  if (d.detail) detail(d.detail);
  if (d.editMeta) { const item = library.items.find(i => i.id === d.editMeta); if (item) editMetadataDialog(item, library, { dialog, toast, load }); }
  if (d.markDone) {
    const item = library.items.find(i => i.id === d.markDone);
    if (item) {
      const done = Boolean(item.progress?.completed);
      try {
        await api('progress', { item_id: item.id, position: done ? 0 : (item.duration || 0), duration: item.duration || null, completed: !done });
        await load();
        if ($('dialog').open) $('dialog').close();
        toast(done ? 'Marked as unplayed' : 'Marked as finished');
      } catch (err) { toast(err.message, true); }
    }
  }
  if (d.jumpItem) {
    if ($('dialog').open) $('dialog').close();
    await player.playAt(d.jumpItem, Number(d.jumpTime || 0));
  }
  if (d.deleteBookmark) {
    try { await api(`bookmarks/${encodeURIComponent(d.deleteBookmark)}`, undefined, 'DELETE'); await load(); toast('Bookmark removed'); }
    catch (err) { toast(err.message, true); }
  }
  if (d.sleepChoice) {
    player.setSleepTimer(d.sleepChoice);
    $('dialog').close();
    toast(d.sleepChoice === 'off' ? 'Sleep timer cleared' : 'Sleep timer active');
  }
  if (d.up) player.move(d.up, -1);
  if (d.remove) player.remove(d.remove);
  if (d.view) { view = d.view; selectedShelf = ''; initialView = false; pageSize = 100; localStorage.setItem('hopper-view', view); render(); if (view === 'folders') await refreshAddedFolders(); }
  if (d.shelf) { view = 'shelf'; selectedShelf = d.shelf; initialView = false; pageSize = 100; render(); }
  if (d.smart) { smartFilter = d.smart; pageSize = 100; render(); }
  if ('folder' in d) { folder = d.folder; pageSize = 100; localStorage.setItem('hopper-folder', folder); render(); }
  if ('queueMore' in d) { queuePage += 100; renderQueue(); }
  if ('more' in d) { pageSize += 100; render(); }
  if ('add' in d) addDialog();
  if ('pair' in d) pairDialog();
  if ('sharedFolders' in d) openSharedFolders();
  if (d.keep) { target.disabled = true; target.textContent = 'Downloading…'; try { await api(`keep/${d.keep}`, {}); toast('Ready to listen offline'); await load(); detail(d.keep); } catch (e) { toast(e.message, true); target.disabled = false; target.textContent = '↓ Keep on this device'; } }
  if (d.unpair && confirm('Unpair this device? Downloaded copies will stay available.')) { try { await api(`peers/${d.unpair}`, undefined, 'DELETE'); await load(); devicesDialog(); } catch (e) { toast(e.message, true); } }
  if ('chapter' in d) { if (player.current !== d.item || !player.media.src) await player.play(d.item); player.seek(Number(d.chapter)); }
});

// Global keyboard shortcuts (disabled when typing in fields or when a modal dialog is open).
document.addEventListener('keydown', e => {
  if (e.metaKey || e.ctrlKey || e.altKey) return;
  if ($('dialog').open) return;
  const tag = document.activeElement?.tagName;
  if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || document.activeElement?.isContentEditable) return;
  if (e.key === ' ') { e.preventDefault(); player.toggle(); }
  else if (e.key === 'j' || e.key === 'J' || e.key === 'ArrowLeft') { e.preventDefault(); player.seek((player.media.currentTime || 0) - 15); }
  else if (e.key === 'l' || e.key === 'L' || e.key === 'ArrowRight') { e.preventDefault(); player.seek((player.media.currentTime || 0) + 30); }
  else if (e.key === 'm' || e.key === 'M') { e.preventDefault(); player.toggleMute(); }
  else if (e.key === 't' || e.key === 'T') { e.preventDefault(); transcript.toggle(); }
  else if (e.key === 'b' || e.key === 'B') { e.preventDefault(); openBookmarkNow(); }
  else if (e.key === '/') { e.preventDefault(); $('search').focus(); $('search').select(); }
  else if (e.key === '?') { e.preventDefault(); shortcutsDialog(dialog); }
});

function openBookmarkNow() {
  const item = player.items.get(player.current);
  if (!item) { toast('Start playing something to drop a bookmark'); return; }
  const pos = player.media.src ? player.media.currentTime : (item.progress?.position || 0);
  const cue = transcript.currentCue(pos);
  bookmarkDialog(item, pos, cue?.text || '', { dialog, toast, load });
}

$('add').onclick = addDialog;
$('pair-side').onclick = pairDialog;
$('devices-nav').onclick = devicesDialog;
$('new-shelf').onclick = () => shelfDialog(null, { dialog, toast, load });
$('edit-shelf-btn').onclick = () => {
  const shelf = (library.shelves || []).find(s => s.id === selectedShelf);
  if (shelf) shelfDialog(shelf, { dialog, toast, load });
};
$('fill-time').onclick = () => fillTimeDialog(library, { dialog, toast, load, player });
$('bookmark-now').onclick = openBookmarkNow;
$('transcript-toggle').onclick = () => transcript.toggle();
$('sleep-timer').onclick = sleepTimerDialog;
$('dialog-close').onclick = () => $('dialog').close();
$('dialog').onclick = e => { if (e.target === $('dialog')) $('dialog').close(); };
$('refresh').onclick = async () => { $('refresh').classList.add('spinning'); await load(true); $('refresh').classList.remove('spinning'); };
$('search').oninput = e => {
  query = e.target.value.toLowerCase();
  pageSize = 100;
  render();
  clearTimeout(searchTimer);
  searchTimer = setTimeout(runDeepSearch, 180);
};
$('sort-select').onchange = e => { sortBy = e.target.value; localStorage.setItem('hopper-sort', sortBy); render(); };
$('group-toggle').onclick = () => { groupSeries = !groupSeries; localStorage.setItem('hopper-group', groupSeries ? '1' : '0'); render(); };
$('spoiler-toggle').onclick = () => { spoilerSafe = !spoilerSafe; localStorage.setItem('hopper-spoiler-safe', spoilerSafe ? '1' : '0'); render(); runDeepSearch(); };
$('play-all').onclick = () => player.playAll(filtered());
$('clear-queue').onclick = () => player.clear();
$('chapters').onclick = () => { if (player.current) detail(player.current); };
$('show-video').onclick = () => { $('video-container').hidden = false; };
$('close-video').onclick = () => { $('video-container').hidden = true; };
for (const id of ['file-input', 'folder-input']) $(id).onchange = e => { upload([...e.target.files]); e.target.value = ''; };
let dragDepth = 0;
window.addEventListener('dragenter', e => { if ([...e.dataTransfer.types].includes('Files')) { e.preventDefault(); dragDepth++; $('drop-overlay').hidden = false; } });
window.addEventListener('dragover', e => e.preventDefault());
window.addEventListener('dragleave', () => { if (--dragDepth <= 0) $('drop-overlay').hidden = true; });
window.addEventListener('drop', e => { e.preventDefault(); dragDepth = 0; $('drop-overlay').hidden = true; upload([...e.dataTransfer.files]); });
document.querySelector('.brand').onclick = e => { e.preventDefault(); view = 'all'; selectedShelf = ''; folder = ''; smartFilter = 'all'; render(); };
await load();
