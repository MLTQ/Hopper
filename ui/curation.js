import { api, escape as esc, time, duration } from './api.js';

export function editMetadataDialog(item, library, { dialog, toast, load }) {
  const shelves = library.shelves || [];
  const memberSet = new Set(shelves.filter(s => s.item_ids.includes(item.id)).map(s => s.id));
  const completed = Boolean(item.progress?.completed);
  dialog(`Edit details`, `
    <p class="dialog-lead">Changes stay in Hopper. Your original file on disk is never modified.</p>
    <form id="meta-form" class="podcast-form">
      <label>Title<input name="title" value="${esc(item.title)}" required></label>
      <div class="form-row">
        <label>Creator / Author<input name="creator" value="${esc(item.creator || '')}" placeholder="Author, host, or artist"></label>
        <label>Media kind
          <select name="kind">
            <option value="audiobook" ${item.kind === 'audiobook' ? 'selected' : ''}>Audiobook</option>
            <option value="audio" ${item.kind === 'audio' ? 'selected' : ''}>Audio</option>
            <option value="podcast" ${item.kind === 'podcast' ? 'selected' : ''}>Podcast</option>
            <option value="video" ${item.kind === 'video' ? 'selected' : ''}>Video</option>
          </select>
        </label>
      </div>
      <div class="form-row">
        <label>Series / Book group<input name="series" value="${esc(item.series || '')}" placeholder="Group multi-part tracks together"></label>
        <label>Album<input name="album" value="${esc(item.album || '')}" placeholder="Optional album name"></label>
      </div>
      <label>Tags (comma-separated)<input name="tags" value="${esc((item.tags || []).join(', '))}" placeholder="e.g. sci-fi, commute, favorites"></label>
      ${shelves.length ? `<fieldset class="shelf-checks"><legend>Shelves</legend>${shelves.map(s => `
        <label class="check-chip"><input type="checkbox" name="shelf" value="${esc(s.id)}" ${memberSet.has(s.id) ? 'checked' : ''}><span>${esc(s.name)}</span></label>
      `).join('')}</fieldset>` : ''}
      <label class="setting-toggle"><span><strong>Archived</strong><small>Hide from main hopper views without deleting the file.</small></span><input type="checkbox" name="archived" ${item.archived ? 'checked' : ''}></label>
      <div class="detail-actions">
        <button class="primary" type="submit">Save changes</button>
        <button class="secondary" type="button" id="toggle-completed">${completed ? 'Mark unplayed' : 'Mark finished'}</button>
        ${item.has_override ? '<button class="text-button" type="button" id="reset-override">Reset edits</button>' : ''}
      </div>
    </form>`);

  const form = document.getElementById('meta-form');
  form.onsubmit = async event => {
    event.preventDefault();
    const data = new FormData(form);
    const submit = form.querySelector('button[type=submit]');
    submit.disabled = true;
    try {
      const tags = String(data.get('tags') || '').split(',').map(t => t.trim()).filter(Boolean);
      await api(`media/${item.id}/override`, {
        title: String(data.get('title') || '').trim() || null,
        creator: String(data.get('creator') || '').trim() || null,
        album: String(data.get('album') || '').trim() || null,
        series: String(data.get('series') || '').trim() || null,
        kind: String(data.get('kind') || '').trim() || null,
        tags,
        archived: data.has('archived'),
      });
      const chosen = new Set(data.getAll('shelf').map(String));
      for (const shelf of shelves) {
        const had = memberSet.has(shelf.id), wants = chosen.has(shelf.id);
        if (wants && !had) await api(`shelves/${encodeURIComponent(shelf.id)}/items/${item.id}`, {});
        if (!wants && had) await api(`shelves/${encodeURIComponent(shelf.id)}/items/${item.id}`, undefined, 'DELETE');
      }
      document.getElementById('dialog').close();
      await load();
      toast('Details updated');
    } catch (e) { toast(e.message, true); }
    finally { submit.disabled = false; }
  };

  document.getElementById('toggle-completed').onclick = async () => {
    try {
      const pos = completed ? 0 : (item.duration || item.progress?.position || 0);
      await api('progress', { item_id: item.id, position: pos, duration: item.duration || null, completed: !completed });
      document.getElementById('dialog').close();
      await load();
      toast(completed ? 'Marked as unplayed' : 'Marked as finished');
    } catch (e) { toast(e.message, true); }
  };

  const reset = document.getElementById('reset-override');
  if (reset) {
    reset.onclick = async () => {
      try {
        await api(`media/${item.id}/override`, undefined, 'DELETE');
        document.getElementById('dialog').close();
        await load();
        toast('Metadata edits cleared');
      } catch (e) { toast(e.message, true); }
    };
  }
}

export function shelfDialog(existing, { dialog, toast, load }) {
  dialog(existing ? 'Edit shelf' : 'New shelf', `
    <p class="dialog-lead">Group tracks, episodes, or audiobooks into a custom shelf that syncs across your paired devices.</p>
    <form id="shelf-form" class="podcast-form">
      <label>Shelf name<input name="name" value="${esc(existing?.name || '')}" placeholder="e.g. Weekend walks, Sci-fi backlog" required maxlength="120"></label>
      <label>Description<input name="description" value="${esc(existing?.description || '')}" placeholder="Optional note" maxlength="500"></label>
      <div class="detail-actions">
        <button class="primary" type="submit">${existing ? 'Save shelf' : 'Create shelf'}</button>
        ${existing ? '<button class="text-button danger-text" type="button" id="delete-shelf">Delete shelf</button>' : ''}
      </div>
    </form>`);
  const form = document.getElementById('shelf-form');
  form.onsubmit = async event => {
    event.preventDefault();
    const data = new FormData(form);
    try {
      await api('shelves', {
        id: existing?.id || null,
        name: String(data.get('name') || '').trim(),
        description: String(data.get('description') || '').trim(),
        item_ids: existing?.item_ids || [],
      });
      document.getElementById('dialog').close();
      await load();
      toast(existing ? 'Shelf updated' : 'Shelf created');
    } catch (e) { toast(e.message, true); }
  };
  const del = document.getElementById('delete-shelf');
  if (del) {
    del.onclick = async () => {
      if (!confirm(`Delete shelf "${existing.name}"? Media files are not affected.`)) return;
      try {
        await api(`shelves/${encodeURIComponent(existing.id)}`, undefined, 'DELETE');
        document.getElementById('dialog').close();
        await load();
        toast('Shelf deleted');
      } catch (e) { toast(e.message, true); }
    };
  }
}

export function bookmarkDialog(item, position, quote, { dialog, toast, load }) {
  dialog('Add bookmark', `
    <p class="dialog-lead">${esc(item.title)} · <strong>${time(position)}</strong></p>
    <form id="bookmark-form" class="podcast-form">
      <label>Note<textarea name="note" rows="3" placeholder="Why did this moment stand out?" autofocus></textarea></label>
      ${quote ? `<label>Captured transcript quote<textarea name="quote" rows="2">${esc(quote)}</textarea></label>`
        : '<label>Quote (optional)<input name="quote" placeholder="Short quote or topic"></label>'}
      <div class="detail-actions">
        <button class="primary" type="submit">Save bookmark</button>
      </div>
    </form>`);
  const form = document.getElementById('bookmark-form');
  form.onsubmit = async event => {
    event.preventDefault();
    const data = new FormData(form);
    try {
      await api('bookmarks', {
        item_id: item.id,
        position,
        note: String(data.get('note') || '').trim(),
        quote: String(data.get('quote') || '').trim(),
      });
      document.getElementById('dialog').close();
      await load();
      toast(`Bookmark saved at ${time(position)}`);
    } catch (e) { toast(e.message, true); }
  };
}

export function fillTimeDialog(library, { dialog, toast, load, player }) {
  const shelves = library.shelves || [];
  dialog('Fill my time', `
    <p class="dialog-lead">Tell Hopper how long you have. It will pack an Up Next queue from your unplayed collection to fit the window.</p>
    <form id="fill-form" class="podcast-form">
      <div class="preset-row">
        ${[15, 25, 40, 60, 90].map(m => `<button type="button" class="chip" data-fill-mins="${m}">${m} min</button>`).join('')}
      </div>
      <label>Listening window (minutes)<input name="minutes" type="number" min="5" max="720" value="30" required></label>
      <div class="form-row">
        <label>Focus on
          <select name="kind">
            <option value="">Anything in library</option>
            <option value="podcast">Podcasts</option>
            <option value="audiobook">Audiobooks</option>
            <option value="audio">Audio</option>
          </select>
        </label>
        <label>From shelf
          <select name="shelf_id">
            <option value="">All shelves</option>
            ${shelves.map(s => `<option value="${esc(s.id)}">${esc(s.name)}</option>`).join('')}
          </select>
        </label>
      </div>
      <label class="setting-toggle"><span><strong>Unplayed &amp; in-progress only</strong><small>Skip items you have already finished.</small></span><input type="checkbox" name="unplayed_only" checked></label>
      <div class="detail-actions">
        <button class="primary" type="submit">Build queue &amp; play</button>
      </div>
    </form>`);
  const form = document.getElementById('fill-form');
  form.querySelectorAll('[data-fill-mins]').forEach(btn => {
    btn.onclick = () => { form.elements.minutes.value = btn.dataset.fillMins; };
  });
  form.onsubmit = async event => {
    event.preventDefault();
    const data = new FormData(form);
    const submit = form.querySelector('button[type=submit]');
    submit.disabled = true;
    try {
      const result = await api('queue/fill', {
        minutes: Number(data.get('minutes')) || 30,
        kind: String(data.get('kind') || '') || null,
        shelf_id: String(data.get('shelf_id') || '') || null,
        unplayed_only: data.has('unplayed_only'),
        include_podcasts: true,
      });
      document.getElementById('dialog').close();
      if (!result.item_ids.length) {
        toast('No matching playable items found for that window', true);
        return;
      }
      await load();
      player.queue = [...result.item_ids];
      player.current = result.item_ids[0];
      await player.play(result.item_ids[0]);
      toast(`Packed ${result.item_ids.length} item${result.item_ids.length === 1 ? '' : 's'} · ${duration(result.total_seconds)}`);
    } catch (e) { toast(e.message, true); }
    finally { submit.disabled = false; }
  };
}

export function shortcutsDialog(dialog) {
  const rows = [
    ['Space', 'Play / Pause'],
    ['J  or  ←', 'Skip back 15 seconds'],
    ['L  or  →', 'Skip forward 30 seconds'],
    ['M', 'Mute / Unmute'],
    ['B', 'Add bookmark at current timestamp'],
    ['T', 'Toggle synced transcript drawer'],
    ['/', 'Focus search'],
    ['?', 'Show keyboard shortcuts'],
  ];
  dialog('Keyboard shortcuts', `<div class="shortcut-list">${rows.map(([k, d]) =>
    `<div class="shortcut-row"><kbd>${esc(k)}</kbd><span>${esc(d)}</span></div>`).join('')}</div>`);
}

export function renderInbox(library, query, { artHtml }) {
  const showsById = new Map((library.podcasts?.shows || []).map(s => [s.id, s]));
  const itemsById = new Map(library.items.map(i => [i.id, i]));
  const episodeMediaIds = new Set();
  const entries = [];

  for (const ep of library.podcasts?.episodes || []) {
    if (ep.original_id) episodeMediaIds.add(ep.original_id);
    if (ep.cleaned_id) episodeMediaIds.add(ep.cleaned_id);
    const mediaId = ep.cleaned_id || ep.original_id;
    const item = mediaId ? itemsById.get(mediaId) : null;
    if (item?.progress?.completed || item?.archived) continue;
    const show = showsById.get(ep.show_id);
    if (!show) continue;
    entries.push({
      sortAt: ep.published || 0,
      kind: 'episode',
      title: ep.title,
      subtitle: show.title,
      duration: item?.duration || ep.duration,
      episode: ep,
      show,
      item,
      cover: ep.artwork_url || show.artwork_url,
    });
  }

  for (const item of library.items) {
    if (episodeMediaIds.has(item.id) || item.archived || item.progress?.completed) continue;
    if (String(item.filename || '').startsWith('.') || String(item.folder || '').split('/').some(s => s.startsWith('.'))) continue;
    entries.push({
      sortAt: item.added_at || 0,
      kind: 'media',
      title: item.title,
      subtitle: item.creator || item.series || item.folder || item.kind,
      duration: item.duration,
      item,
    });
  }

  const q = query.trim().toLowerCase();
  const visible = entries
    .filter(e => !q || `${e.title} ${e.subtitle}`.toLowerCase().includes(q))
    .sort((a, b) => b.sortAt - a.sortAt)
    .slice(0, 80);

  if (!visible.length) {
    return `<div class="empty-filter"><span>✓</span><h2>Inbox zero.</h2><p>Every new podcast episode and freshly added file is caught up.</p></div>`;
  }

  return `<div class="inbox-list">${visible.map(entry => {
    if (entry.kind === 'episode') {
      const ep = entry.episode;
      const ready = Boolean(entry.item);
      const badge = ep.cleaned_id ? '<span class="pill accent-pill">Cleaned</span>' : ready ? '<span class="pill">Downloaded</span>' : '<span class="pill muted-pill">New episode</span>';
      return `<article class="inbox-row">
        <div class="inbox-art">${entry.item ? artHtml(entry.item) : `<div class="art tone-1">${entry.cover ? `<img src="${esc(entry.cover)}" alt="" loading="lazy" referrerpolicy="no-referrer">` : '◉'}</div>`}</div>
        <div class="inbox-copy">
          <div class="inbox-meta">${badge}<span>${esc(entry.subtitle)}</span>${ep.published > 0 ? `<span>· ${new Date(ep.published * 1000).toLocaleDateString()}</span>` : ''}${entry.duration ? `<span>· ${time(entry.duration)}</span>` : ''}</div>
          <strong>${esc(entry.title)}</strong>
        </div>
        <div class="inbox-actions">
          <button class="primary" data-episode-play="${esc(ep.id)}">${ready ? '▶ Play' : '↓ Play'}</button>
          ${entry.item ? `<button class="secondary" data-play-next="${esc(entry.item.id)}" title="Play next">↳ Next</button>` : `<button class="secondary" data-episode-queue="${esc(ep.id)}" title="Queue">＋</button>`}
          ${entry.item ? `<button class="icon-button" data-mark-done="${esc(entry.item.id)}" title="Mark finished">✓</button>` : ''}
        </div>
      </article>`;
    }
    const item = entry.item;
    return `<article class="inbox-row">
      <div class="inbox-art">${artHtml(item)}</div>
      <div class="inbox-copy">
        <div class="inbox-meta"><span class="pill">${esc(item.kind)}</span><span>${esc(entry.subtitle)}</span>${item.duration ? `<span>· ${time(item.duration)}</span>` : ''}</div>
        <strong>${esc(item.title)}</strong>
        ${item.progress?.position ? `<progress max="${item.duration || item.progress.position}" value="${item.progress.position}"></progress>` : ''}
      </div>
      <div class="inbox-actions">
        <button class="primary" data-play="${esc(item.id)}">▶ Play</button>
        <button class="secondary" data-play-next="${esc(item.id)}" title="Play next">↳ Next</button>
        <button class="icon-button" data-mark-done="${esc(item.id)}" title="Mark finished">✓</button>
        <button class="icon-button" data-edit-meta="${esc(item.id)}" title="Edit details">✎</button>
      </div>
    </article>`;
  }).join('')}</div>`;
}

export function renderBookmarksView(library, query, { artHtml }) {
  const itemsById = new Map(library.items.map(i => [i.id, i]));
  const q = query.trim().toLowerCase();
  const list = (library.bookmarks || []).filter(bm => {
    const item = itemsById.get(bm.item_id);
    return !q || `${bm.note} ${bm.quote} ${item?.title || ''} ${item?.creator || ''}`.toLowerCase().includes(q);
  });
  if (!list.length) {
    return `<div class="empty-filter"><span>☆</span><h2>No bookmarks yet.</h2><p>Press <kbd>B</kbd> or click ☆ in the player while listening to save a moment with a note or quote.</p></div>`;
  }
  return `<div class="bookmark-list">${list.map(bm => {
    const item = itemsById.get(bm.item_id);
    return `<article class="bookmark-card">
      <div class="bookmark-head">
        ${item ? artHtml(item, 'small-art') : '<div class="art tone-0 small-art">☆</div>'}
        <div class="bookmark-meta">
          <strong>${esc(item?.title || 'Audio item')}</strong>
          <small>${esc(item?.creator || item?.folder || '')} · Saved at <b>${time(bm.position)}</b></small>
        </div>
        <div class="bookmark-actions">
          <button class="secondary" data-jump-item="${esc(bm.item_id)}" data-jump-time="${bm.position}">▶ ${time(bm.position)}</button>
          <button class="icon-button" data-delete-bookmark="${esc(bm.id)}" title="Delete bookmark" aria-label="Delete bookmark">×</button>
        </div>
      </div>
      ${bm.quote ? `<blockquote class="bookmark-quote">“${esc(bm.quote)}”</blockquote>` : ''}
      ${bm.note ? `<p class="bookmark-note">${esc(bm.note)}</p>` : ''}
    </article>`;
  }).join('')}</div>`;
}

export function renderSeriesGroups(items, { artHtml }) {
  const groups = new Map();
  for (const item of items) {
    const key = item.series || item.album || item.folder || item.title;
    if (!groups.has(key)) groups.set(key, []);
    groups.get(key).push(item);
  }
  const entries = [...groups.entries()].sort(([a], [b]) => a.localeCompare(b, undefined, { numeric: true }));
  return `<div class="series-grid">${entries.map(([name, members]) => {
    const first = members[0];
    const totalDur = members.reduce((s, m) => s + (m.duration || 0), 0);
    const listened = members.reduce((s, m) => s + (m.progress?.completed ? (m.duration || 0) : (m.progress?.position || 0)), 0);
    const doneCount = members.filter(m => m.progress?.completed).length;
    const ids = members.map(m => m.id).join(',');
    const resume = members.find(m => !m.progress?.completed) || first;
    return `<article class="series-card">
      <div class="series-head">
        ${artHtml(first, 'series-art')}
        <div class="series-copy">
          <strong>${esc(name)}</strong>
          <small>${esc(first.creator || first.kind)} · ${members.length} part${members.length === 1 ? '' : 's'} · ${duration(totalDur)}</small>
          <div class="series-progress">
            <progress max="${totalDur || 1}" value="${listened}"></progress>
            <span>${doneCount}/${members.length} done</span>
          </div>
        </div>
      </div>
      <div class="series-actions">
        <button class="primary" data-play-series="${esc(ids)}" data-play-start="${esc(resume.id)}">▶ ${listened > 0 && doneCount < members.length ? 'Continue' : 'Play all'}</button>
        <details class="series-tracks"><summary>Show ${members.length} track${members.length === 1 ? '' : 's'}</summary>
          <ul>${members.map((m, idx) => `<li><button class="text-button" data-play="${esc(m.id)}"><span>${idx + 1}. ${esc(m.title)}</span><small>${m.progress?.completed ? '✓' : time(m.duration)}</small></button></li>`).join('')}</ul>
        </details>
      </div>
    </article>`;
  }).join('')}</div>`;
}

export function renderSearchResults(response, { spoilerSafe }) {
  if (!response) return '';
  const hits = response.hits || [];
  if (!hits.length && !response.spoiler_filtered) return '';
  const badges = { transcript: 'Transcript', chapter: 'Chapter', bookmark: 'Bookmark', episode: 'Show notes', media: 'Library' };
  const deepHits = hits.filter(h => h.source_type !== 'media');
  if (!deepHits.length && !response.spoiler_filtered) return '';
  return `<section class="deep-search">
    <div class="deep-search-head">
      <span class="eyebrow">DEEP MATCHES · TRANSCRIPTS, CHAPTERS &amp; BOOKMARKS</span>
      ${response.spoiler_filtered ? `<span class="spoiler-note">🛡 ${response.spoiler_filtered} later match${response.spoiler_filtered === 1 ? '' : 'es'} hidden by spoiler guard</span>` : ''}
    </div>
    ${deepHits.length ? `<div class="search-hits">${deepHits.slice(0, 15).map(hit => `
      <button class="search-hit" data-jump-item="${esc(hit.item_id)}" data-jump-time="${hit.timestamp}">
        <span class="pill">${esc(badges[hit.source_type] || hit.source_type)}</span>
        <div class="hit-copy">
          <strong>${esc(hit.title)}</strong>
          <small>${esc(hit.snippet)}</small>
        </div>
        <span class="hit-time">${hit.timestamp > 0 ? time(hit.timestamp) : 'Open'}</span>
      </button>`).join('')}</div>` : (spoilerSafe ? '<p class="hint">All deep matches occurred ahead of your current playback position.</p>' : '')}
  </section>`;
}
