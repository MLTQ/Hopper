import { api, time, tone, initials } from './api.js';

export class Player {
  constructor(onChange, onError, hooks = {}) {
    this.media = document.getElementById('media');
    this.items = new Map(); this.queue = []; this.current = null; this.loading = 0;
    this.onChange = onChange; this.onError = onError;
    this.onTimeUpdate = hooks.onTimeUpdate || (() => {});
    this.onItemChange = hooks.onItemChange || (() => {});
    this.saves = Promise.resolve(); this.queueSaves = Promise.resolve();
    this.lastSave = 0; this.loadedId = null; this.prefs = { kind_rates: {}, show_rates: {} };
    this.artworkToken = '';
    this.sleepUntil = null; this.sleepMode = 'off'; this.sleepChapterStart = null;

    // Restore saved volume & mute.
    const savedVol = Number(localStorage.getItem('hopper-volume'));
    if (Number.isFinite(savedVol) && savedVol >= 0 && savedVol <= 1) this.media.volume = savedVol;
    this.media.muted = localStorage.getItem('hopper-muted') === '1';

    this.media.addEventListener('timeupdate', () => {
      this.paint();
      this.onTimeUpdate(this.media.currentTime || 0);
      this.checkSleepChapter();
      if (Date.now() - this.lastSave > 10000) this.save();
    });
    this.media.addEventListener('play', () => this.paint());
    this.media.addEventListener('pause', () => { this.save(); this.paint(); });
    this.media.addEventListener('seeked', () => this.save());
    this.media.addEventListener('ended', () => {
      this.save(true);
      if (this.sleepMode === 'track') { this.clearSleep(); return; }
      this.next();
    });
    this.media.addEventListener('error', () => { if (this.media.src) this.onError('This file could not play. Check its source device and whether this format is supported by your system.'); this.paint(); });
    this.media.addEventListener('waiting', () => { document.getElementById('playback-status').textContent = 'BUFFERING…'; });
    document.getElementById('toggle-play').onclick = () => this.toggle();
    document.getElementById('previous').onclick = () => this.next(-1);
    document.getElementById('next').onclick = () => this.next();
    document.getElementById('rewind').onclick = () => this.seek(this.media.currentTime - 15);
    document.getElementById('forward').onclick = () => this.seek(this.media.currentTime + 30);
    document.getElementById('seek').onchange = e => this.seek(Number(e.target.value));
    document.getElementById('rate').onchange = e => {
      const rate = Number(e.target.value);
      this.media.playbackRate = rate;
      this.rememberRate(rate);
    };
    const volume = document.getElementById('volume');
    if (volume) {
      volume.value = String(this.media.volume);
      volume.oninput = e => {
        this.media.volume = Number(e.target.value);
        if (this.media.volume > 0 && this.media.muted) this.media.muted = false;
        localStorage.setItem('hopper-volume', String(this.media.volume));
        localStorage.setItem('hopper-muted', this.media.muted ? '1' : '0');
        this.paintVolume();
      };
    }
    const mute = document.getElementById('mute');
    if (mute) mute.onclick = () => this.toggleMute();
    this.paintVolume();

    this.media.addEventListener('loadedmetadata', () => this.paint());
    this.media.addEventListener('playing', () => this.paint());
    if ('mediaSession' in navigator) {
      for (const [name, handler] of Object.entries({
        play: () => this.toggle(true), pause: () => this.media.pause(),
        previoustrack: () => this.next(-1), nexttrack: () => this.next(),
        seekbackward: () => this.seek(this.media.currentTime - 15),
        seekforward: () => this.seek(this.media.currentTime + 30),
        seekto: d => this.seek(d.seekTime),
      })) {
        try { navigator.mediaSession.setActionHandler(name, handler); } catch {}
      }
    }
    setInterval(() => this.tickSleep(), 1000);
  }

  toggleMute() {
    this.media.muted = !this.media.muted;
    localStorage.setItem('hopper-muted', this.media.muted ? '1' : '0');
    this.paintVolume();
  }

  paintVolume() {
    const mute = document.getElementById('mute');
    const volume = document.getElementById('volume');
    if (volume) volume.value = String(this.media.muted ? 0 : this.media.volume);
    if (mute) {
      const muted = this.media.muted || this.media.volume === 0;
      const waves = muted
        ? '<line x1="23" y1="9" x2="17" y2="15"/><line x1="17" y1="9" x2="23" y2="15"/>'
        : this.media.volume < 0.5
          ? '<path d="M15.5 8.5a5 5 0 0 1 0 7"/>'
          : '<path d="M15.5 8.5a5 5 0 0 1 0 7"/><path d="M19 5a10 10 0 0 1 0 14"/>';
      mute.innerHTML = `<svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><polygon points="11 5 6 9 2 9 2 15 6 15 11 19 11 5"/>${waves}</svg>`;
      mute.setAttribute('aria-label', muted ? 'Unmute' : 'Mute');
    }
  }

  setSleepTimer(mode) {
    this.sleepMode = mode;
    if (mode === 'off') {
      this.sleepUntil = null;
      this.sleepChapterStart = null;
    } else if (mode === 'track') {
      this.sleepUntil = null;
    } else if (mode === 'chapter') {
      this.sleepUntil = null;
      const ch = this.currentChapter();
      this.sleepChapterStart = ch ? ch.start : null;
    } else {
      const mins = Number(mode);
      this.sleepUntil = Date.now() + mins * 60 * 1000;
    }
    this.paintSleep();
  }

  clearSleep() {
    this.sleepMode = 'off';
    this.sleepUntil = null;
    this.sleepChapterStart = null;
    this.media.pause();
    this.paintSleep();
  }

  tickSleep() {
    if (this.sleepUntil) {
      if (Date.now() >= this.sleepUntil) {
        this.clearSleep();
      } else {
        this.paintSleep();
      }
    }
  }

  checkSleepChapter() {
    if (this.sleepMode !== 'chapter' || this.media.paused) return;
    const ch = this.currentChapter();
    if (ch && this.sleepChapterStart !== null && ch.start !== this.sleepChapterStart) {
      this.clearSleep();
    }
  }

  paintSleep() {
    const btn = document.getElementById('sleep-timer');
    if (!btn) return;
    if (this.sleepMode === 'off') {
      btn.textContent = '☾';
      btn.classList.remove('active-toggle');
      btn.title = 'Sleep timer';
    } else if (this.sleepMode === 'track') {
      btn.textContent = '☾ End';
      btn.classList.add('active-toggle');
      btn.title = 'Sleep at end of track';
    } else if (this.sleepMode === 'chapter') {
      btn.textContent = '☾ Ch';
      btn.classList.add('active-toggle');
      btn.title = 'Sleep at end of chapter';
    } else if (this.sleepUntil) {
      const rem = Math.max(0, Math.ceil((this.sleepUntil - Date.now()) / 1000));
      btn.textContent = `☾ ${time(rem)}`;
      btn.classList.add('active-toggle');
      btn.title = `Sleep in ${time(rem)}`;
    }
  }

  currentChapter() {
    const item = this.items.get(this.current);
    const chapters = this.extraChapters || item?.chapters || [];
    const now = this.media.currentTime || 0;
    let chapter = null;
    for (const cue of chapters) {
      if (cue.start > now) break;
      if (cue.end == null || now < cue.end) chapter = cue;
    }
    return chapter;
  }

  preferredRate(item) {
    if (!item) return 1;
    const ep = this.episodeArt?.get(item.id)?.episode;
    if (ep && this.prefs?.show_rates?.[ep.show_id]) return Number(this.prefs.show_rates[ep.show_id]);
    if (this.prefs?.kind_rates?.[item.kind]) return Number(this.prefs.kind_rates[item.kind]);
    return Number(this.prefs?.default_rate || 1);
  }

  async rememberRate(rate) {
    const item = this.items.get(this.current);
    if (!item) return;
    const next = {
      default_rate: this.prefs?.default_rate ?? null,
      kind_rates: { ...(this.prefs?.kind_rates || {}) },
      show_rates: { ...(this.prefs?.show_rates || {}) },
      skip_back: this.prefs?.skip_back ?? null,
      skip_forward: this.prefs?.skip_forward ?? null,
    };
    const ep = this.episodeArt?.get(item.id)?.episode;
    if (ep) next.show_rates[ep.show_id] = rate;
    else next.kind_rates[item.kind] = rate;
    this.prefs = next;
    try { await api('prefs', next); } catch {}
  }

  update(library) {
    this.items = new Map(library.items.map(item => [item.id, item]));
    this.artworkToken = library.artwork_token || '';
    if (library.prefs) this.prefs = library.prefs;
    const covers = new Map((library.podcasts?.shows || []).map(show => [show.id, show.artwork_url]));
    this.episodeArt = new Map();
    for (const episode of library.podcasts?.episodes || []) {
      for (const id of [episode.original_id, episode.cleaned_id]) {
        if (id) this.episodeArt.set(id, { cover: episode.artwork_url || covers.get(episode.show_id), episode });
      }
    }
    if (!this.initialized) {
      this.queue = library.queue.items.filter(id => this.items.has(id));
      this.current = library.queue.current && this.items.has(library.queue.current) ? library.queue.current : null;
      this.initialized = true;
      if (this.current) this.onItemChange(this.items.get(this.current));
    }
    this.paint();
  }

  async persist() {
    const queue = { items: [...this.queue], current: this.current && this.queue.includes(this.current) ? this.current : null };
    try { this.queueSaves = this.queueSaves.catch(() => {}).then(() => api('queue', queue)); await this.queueSaves; }
    catch (e) { this.onError(e.message); }
    this.onChange();
  }

  async playAt(id, seconds) {
    if (this.current === id && this.media.src) {
      this.seek(seconds);
      if (this.media.paused) await this.toggle(true);
      return;
    }
    await this.play(id, seconds);
  }

  async play(id, explicitStart = null) {
    const item = this.items.get(id); if (!item) return;
    const attempt = ++this.loading;
    this.save(); this.media.pause(); this.loadedId = null; this.media.removeAttribute('src'); this.media.load();
    if (!this.queue.includes(id)) this.queue.push(id);
    this.current = id; this.extraChapters = undefined;
    this.onItemChange(item);
    this.onChange(); this.paint();
    document.getElementById('playback-status').textContent = 'CONNECTING…';
    try {
      const result = await api(`play/${id}`, {});
      if (attempt !== this.loading) return;
      const start = explicitStart !== null ? explicitStart : (item.progress && !item.progress.completed ? item.progress.position : 0);
      this.media.src = new URL(result.path, location.href).href;
      this.extraChapters = undefined;
      const episode = this.episodeArt?.get(id)?.episode;
      if (episode?.original_id === id && episode.chapters_url && !item.chapters.some(c => c.artwork_url)) {
        api(`podcasts/chapters/${episode.id}`).then(chapters => {
          if (attempt === this.loading) { this.extraChapters = chapters; this.paint(); }
        }).catch(() => {});
      }
      this.media.onloadedmetadata = () => {
        if (attempt !== this.loading) return;
        this.loadedId = id;
        this.media.currentTime = Math.min(start, Number.isFinite(this.media.duration) ? Math.max(0, this.media.duration - 1) : start);
      };
      const rate = this.preferredRate(item);
      const rateSelect = document.getElementById('rate');
      if (rateSelect && [...rateSelect.options].some(o => Number(o.value) === rate)) rateSelect.value = String(rate);
      this.media.playbackRate = rate;
      document.getElementById('show-video').hidden = item.kind !== 'video';
      if (item.kind === 'video') document.getElementById('video-container').hidden = false;
      await this.persist(); if (attempt !== this.loading) return; await this.media.play();
    } catch (e) { this.onError(e.message); this.paint(); }
  }

  async toggle(forcePlay = false) {
    if (!this.media.src) { const id = this.current || this.queue[0]; if (id) await this.play(id); return; }
    if (this.media.paused || forcePlay) { try { await this.media.play(); } catch (e) { this.onError(e.message); } }
    else this.media.pause();
  }

  enqueue(id) { if (!this.queue.includes(id)) this.queue.push(id); this.persist(); }

  playNext(id) {
    this.queue = this.queue.filter(x => x !== id);
    const idx = this.current ? this.queue.indexOf(this.current) : -1;
    if (idx >= 0) this.queue.splice(idx + 1, 0, id);
    else this.queue.unshift(id);
    this.persist();
  }

  reorder(from, to) {
    if (from === to || from < 0 || to < 0 || from >= this.queue.length || to >= this.queue.length) return;
    const [moved] = this.queue.splice(from, 1);
    this.queue.splice(to, 0, moved);
    this.persist();
  }

  async playAll(items, start = items[0]?.id) { this.queue = items.map(item => item.id); if (start) await this.play(start); }
  move(id, by) { const i = this.queue.indexOf(id), j = i + by; if (j < 0 || j >= this.queue.length) return; [this.queue[i], this.queue[j]] = [this.queue[j], this.queue[i]]; this.persist(); }
  stop() { ++this.loading; this.save(); this.media.pause(); this.loadedId = null; this.media.onloadedmetadata = null; this.media.removeAttribute('src'); this.media.load(); this.current = null; this.onItemChange(null); }
  remove(id) { if (id === this.current) this.stop(); this.queue = this.queue.filter(x => x !== id); this.persist(); this.paint(); }
  clear() { this.stop(); this.queue = []; this.persist(); this.paint(); }
  next(by = 1) { const i = this.queue.indexOf(this.current); const id = this.queue[i + by]; if (id) this.play(id); else this.paint(); }
  seek(value) { if (!this.media.src) return; this.media.currentTime = Math.max(0, Math.min(value, Number.isFinite(this.media.duration) ? this.media.duration : value)); }
  save(completed = this.media.ended) {
    if (!this.loadedId || !this.media.src || this.media.readyState === 0) return;
    const item_id = this.loadedId, position = this.media.currentTime, duration = Number.isFinite(this.media.duration) ? this.media.duration : null;
    this.lastSave = Date.now();
    const item = this.items.get(item_id); if (item) item.progress = { position, duration, completed };
    this.saves = this.saves.then(() => api('progress', { item_id, position, duration, completed })).catch(e => this.onError(e.message));
  }

  coverUrls(item, chapter) {
    if (!item) return [];
    const urls = [];
    if (chapter?.artwork_url && /^https?:\/\//i.test(chapter.artwork_url)) urls.push(chapter.artwork_url);
    const epCover = this.episodeArt?.get(item.id)?.cover;
    if (epCover && /^https?:\/\//i.test(epCover)) urls.push(epCover);
    if (item.has_artwork && this.artworkToken) urls.push(`artwork/${item.id}?grant=${encodeURIComponent(this.artworkToken)}`);
    return urls;
  }

  paint() {
    const item = this.items.get(this.current), media = this.media;
    document.getElementById('player-title').textContent = item?.title || 'Your next good listen';
    const chapter = this.currentChapter();
    document.getElementById('player-subtitle').textContent = item
      ? [chapter?.title, item.creator || item.series || item.folder || 'From your collection'].filter(Boolean).join(' · ')
      : 'Pick something from your hopper';
    const urls = this.coverUrls(item, chapter);
    const art = document.getElementById('player-art');
    const key = JSON.stringify([item?.id, ...urls]);
    if (art.dataset.cover !== key) {
      art.dataset.cover = key; art.className = `art ${item ? tone(item.id) : 'tone-0'}`;
      art.textContent = item ? initials(item) : '♪';
      if (urls.length) {
        const image = new Image(); image.alt = ''; image.referrerPolicy = 'no-referrer';
        let next = 1;
        image.onerror = () => { if (next < urls.length) image.src = urls[next++]; else image.remove(); };
        image.src = urls[0]; art.append(image);
      }
      if (item && 'mediaSession' in navigator && typeof MediaMetadata !== 'undefined') {
        navigator.mediaSession.metadata = new MediaMetadata({
          title: item.title, artist: item.creator, album: item.album,
          artwork: urls.map(src => ({ src: new URL(src, location.href).href })),
        });
      }
    }
    document.getElementById('toggle-play').textContent = media.paused ? '▶' : 'Ⅱ';
    document.getElementById('toggle-play').setAttribute('aria-label', media.paused ? 'Play' : 'Pause');
    const total = Number.isFinite(media.duration) ? media.duration : item?.duration || 0;
    const position = media.src ? media.currentTime : item?.progress?.position || 0;
    document.getElementById('elapsed').textContent = time(position);
    document.getElementById('duration').textContent = time(total);
    const seek = document.getElementById('seek'); seek.max = total || 1; if (document.activeElement !== seek) seek.value = position;
    document.getElementById('playback-status').textContent = item ? media.paused ? 'PAUSED' : 'IN YOUR OWN WORLD' : 'READY WHEN YOU ARE';
    if ('mediaSession' in navigator) { navigator.mediaSession.playbackState = !item ? 'none' : media.paused ? 'paused' : 'playing'; }
  }
}
