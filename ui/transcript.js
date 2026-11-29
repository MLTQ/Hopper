import { api, escape as esc, time } from './api.js';

export class TranscriptDrawer {
  constructor({ onSeek, onBookmark }) {
    this.onSeek = onSeek;
    this.onBookmark = onBookmark;
    this.open = false;
    this.itemId = null;
    this.cues = [];
    this.activeIndex = -1;
    this.filter = '';
    this.el = document.getElementById('transcript-drawer');
    this.body = document.getElementById('transcript-body');
    this.search = document.getElementById('transcript-search');
    document.getElementById('transcript-close')?.addEventListener('click', () => this.toggle(false));
    this.search?.addEventListener('input', e => {
      this.filter = e.target.value.trim().toLowerCase();
      this.render();
    });
    this.body?.addEventListener('click', e => {
      const bmBtn = e.target.closest('[data-cue-bookmark]');
      if (bmBtn) {
        const cue = this.cues[Number(bmBtn.dataset.cueBookmark)];
        if (cue) this.onBookmark(cue.start, cue.text);
        return;
      }
      const line = e.target.closest('[data-cue-seek]');
      if (line) this.onSeek(Number(line.dataset.cueSeek));
    });
  }

  toggle(force) {
    this.open = force === undefined ? !this.open : Boolean(force);
    if (this.el) this.el.hidden = !this.open;
    document.getElementById('transcript-toggle')?.classList.toggle('active-toggle', this.open);
    if (this.open) this.render();
  }

  async load(itemId) {
    if (this.itemId === itemId) return;
    this.itemId = itemId;
    this.cues = [];
    this.activeIndex = -1;
    if (!itemId) { this.render(); return; }
    try {
      this.cues = await api(`transcript/${itemId}`);
    } catch {
      this.cues = [];
    }
    this.render();
  }

  currentCue(seconds) {
    if (!this.cues.length) return null;
    return this.cues.find(c => seconds >= c.start && seconds <= c.end)
      || this.cues.filter(c => c.start <= seconds).at(-1)
      || null;
  }

  syncTime(seconds) {
    if (!this.open || !this.cues.length) return;
    let idx = -1;
    for (let i = 0; i < this.cues.length; i++) {
      if (seconds >= this.cues[i].start && seconds <= this.cues[i].end) { idx = i; break; }
      if (this.cues[i].start <= seconds) idx = i;
    }
    if (idx === this.activeIndex) return;
    this.activeIndex = idx;
    if (!this.body) return;
    this.body.querySelectorAll('.cue-row.active').forEach(el => el.classList.remove('active'));
    const activeEl = this.body.querySelector(`.cue-row[data-cue-index="${idx}"]`);
    if (activeEl) {
      activeEl.classList.add('active');
      if (!this.filter) activeEl.scrollIntoView({ block: 'nearest', behavior: 'smooth' });
    }
  }

  render() {
    if (!this.body) return;
    if (!this.itemId) {
      this.body.innerHTML = '<p class="hint">Play an episode with a transcript to follow along here.</p>';
      return;
    }
    if (!this.cues.length) {
      this.body.innerHTML = '<p class="hint">No timestamped transcript is available for this item yet.</p>';
      return;
    }
    const visible = this.cues
      .map((cue, index) => ({ cue, index }))
      .filter(({ cue }) => !this.filter || cue.text.toLowerCase().includes(this.filter));
    if (!visible.length) {
      this.body.innerHTML = '<p class="hint">No lines matched that filter.</p>';
      return;
    }
    this.body.innerHTML = visible.map(({ cue, index }) => `
      <div class="cue-row ${index === this.activeIndex ? 'active' : ''}" data-cue-index="${index}">
        <button class="cue-seek" data-cue-seek="${cue.start}">
          <span class="cue-time">${time(cue.start)}</span>
          <span class="cue-text">${esc(cue.text)}</span>
        </button>
        <button class="icon-button cue-bm" data-cue-bookmark="${index}" title="Save quote as bookmark" aria-label="Bookmark line">☆</button>
      </div>`).join('');
  }
}
