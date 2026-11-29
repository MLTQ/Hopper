import { api, escape as esc, time } from './api.js';

export function cuttingRoom(catalogue, localDeviceId = '') {
  const jobs = [...catalogue.jobs].sort((a, b) => Number(active(b)) - Number(active(a)) || b.created_at - a.created_at);
  const rows = jobs.map(job => {
    const show = catalogue.shows.find(s => s.id === job.show_id);
    if (!show) return '';
    const episode = catalogue.episodes.find(e => e.id === job.episode_id);
    const canInspect = !active(job) && (job.has_analysis || job.state === 'ready') && (!localDeviceId || show.owner.id === localDeviceId);
    return `<article class="episode-row">
      <div>
        <button class="text-button" data-podcast-show="${esc(show.id)}"><strong>${esc(episode?.title || show.title)}</strong></button>
        <small>${esc(show.title)} · ${esc(show.owner.name)}</small>
        <p class="job-status ${job.state === 'failed' ? 'job-error' : ''}">${esc(job.message)}${job.removed_seconds > 0 ? ` · ${time(job.removed_seconds)} removed` : ''}</p>
      </div>
      <div class="episode-actions">
        ${canInspect ? `<button class="secondary" data-job-inspect="${esc(job.id)}">Inspect &amp; edit</button>` : ''}
        ${active(job) ? `<button class="secondary" data-job-cancel="${esc(job.id)}" data-owner="${esc(show.owner.id)}">Cancel</button>` : ['failed', 'cancelled'].includes(job.state) ? `<button class="secondary" data-job-retry="${esc(job.id)}" data-owner="${esc(show.owner.id)}">Retry</button>` : ''}
      </div>
    </article>`;
  }).join('');
  return '<div class="podcast-toolbar"><button class="text-button" data-podcast-back>‹ All podcasts</button></div>' +
    (rows ? `<div class="episode-list">${rows}</div>` : '<p class="empty-filter">Choose an episode and select Cut ads to send it here.</p>');
}

export async function inspectJobDialog(jobId, { dialog, toast, load, player }) {
  let view;
  try {
    view = await api(`podcasts/jobs/${encodeURIComponent(jobId)}/analysis`);
  } catch (e) {
    toast(e.message, true);
    return;
  }
  const total = Math.max(view.source_duration || 1, 1);
  const cleanDuration = Math.max(0, total - (view.removed_seconds || 0));
  const timelineHtml = `
    <div class="edit-timeline" aria-label="Detected segments timeline">
      <div class="timeline-track">
        ${view.segments.map(seg => {
          const left = (seg.start / total) * 100;
          const width = Math.max(0.8, ((seg.end - seg.start) / total) * 100);
          const cls = seg.active_cut ? 'seg-cut' : seg.excluded ? 'seg-restored' : 'seg-kept';
          return `<button type="button" class="timeline-seg ${cls}" data-seg-left="${left.toFixed(2)}" data-seg-width="${width.toFixed(2)}" title="${esc(seg.kind.toUpperCase())} ${time(seg.start)}–${time(seg.end)} (${Math.round(seg.confidence * 100)}%)" data-preview-seg="${seg.start}"></button>`;
        }).join('')}
      </div>
      <div class="timeline-legend">
        <span><i class="leg-dot kept"></i> Kept audio (${time(cleanDuration)})</span>
        <span><i class="leg-dot cut"></i> Cut (${time(view.removed_seconds)})</span>
        <span><i class="leg-dot restored"></i> Restored by you</span>
      </div>
    </div>`;

  const segRows = view.segments.length ? view.segments.map(seg => `
    <label class="segment-row ${seg.active_cut ? 'is-cut' : ''}">
      <input type="checkbox" name="cut" value="${seg.index}" ${seg.active_cut ? 'checked' : ''} ${!seg.would_cut && !seg.excluded ? 'disabled' : ''}>
      <div class="segment-copy">
        <div class="segment-meta">
          <span class="pill ${seg.kind === 'ad' ? 'accent-pill' : ''}">${esc(seg.kind)}</span>
          <strong>${time(seg.start)} – ${time(seg.end)}</strong>
          <small>${Math.max(1, Math.round(seg.end - seg.start))}s · ${Math.round(seg.confidence * 100)}% confidence</small>
        </div>
        <p>${esc(seg.reason || 'No note provided by agent')}</p>
      </div>
      ${view.original_id ? `<button type="button" class="secondary seg-preview" data-preview-seg="${seg.start}" title="Listen from 3s before segment">▶ Preview</button>` : ''}
    </label>`).join('') : '<p class="hint">No candidate ad segments were reported by the agent.</p>';

  dialog(`Edit desk · ${view.episode_title || 'Episode'}`, `
    <p class="dialog-lead">${esc(view.show_title)} · Original ${time(total)} → Cleaned ${time(cleanDuration)}. Uncheck any cut to restore it and re-render locally without calling your LLM again.</p>
    ${timelineHtml}
    <form id="edit-desk-form" class="podcast-form">
      <div class="segment-list">${segRows}</div>
      <div class="form-row">
        <label>Crossfade at cuts
          <select name="fade_ms">
            <option value="0" ${view.options.fade_ms === 0 ? 'selected' : ''}>Off — direct stitch</option>
            <option value="20" ${view.options.fade_ms === 20 ? 'selected' : ''}>Short · 20 ms</option>
            <option value="100" ${view.options.fade_ms === 100 ? 'selected' : ''}>Soft · 100 ms</option>
            <option value="250" ${view.options.fade_ms === 250 ? 'selected' : ''}>Long · 250 ms</option>
          </select>
        </label>
        <label class="setting-toggle">
          <span><strong>Keep show promos</strong></span>
          <input type="checkbox" name="keep_promos" ${view.options.keep_promos ? 'checked' : ''}>
        </label>
      </div>
      <div class="detail-actions">
        <button class="primary" type="submit">Apply &amp; re-render locally</button>
        ${view.output_id ? `<button type="button" class="secondary" id="play-cleaned-now">▶ Play cleaned</button>` : ''}
      </div>
    </form>`);

  const panel = document.getElementById('dialog-body');
  panel.querySelectorAll('.timeline-seg').forEach(segEl => {
    segEl.style.left = `${segEl.dataset.segLeft}%`;
    segEl.style.width = `${segEl.dataset.segWidth}%`;
  });
  panel.querySelectorAll('[data-preview-seg]').forEach(btn => {
    btn.onclick = () => {
      if (!view.original_id) return;
      const start = Math.max(0, Number(btn.dataset.previewSeg) - 3);
      player.playAt(view.original_id, start);
      toast(`Previewing original at ${time(start)}`);
    };
  });
  const playClean = document.getElementById('play-cleaned-now');
  if (playClean && view.output_id) {
    playClean.onclick = () => {
      document.getElementById('dialog').close();
      player.play(view.output_id);
    };
  }
  const form = document.getElementById('edit-desk-form');
  form.onsubmit = async event => {
    event.preventDefault();
    const submit = form.querySelector('button[type=submit]');
    submit.disabled = true;
    submit.textContent = 'Re-rendering locally…';
    try {
      const checked = new Set([...form.querySelectorAll('input[name=cut]:checked')].map(i => Number(i.value)));
      const excluded = view.segments.filter(s => s.would_cut && !checked.has(s.index)).map(s => s.index);
      await api(`podcasts/jobs/${encodeURIComponent(jobId)}/rerender`, {
        excluded_segments: excluded,
        fade_ms: Number(form.elements.fade_ms.value),
        keep_promos: form.elements.keep_promos.checked,
      });
      await load();
      toast('Re-rendered from cached analysis');
      await inspectJobDialog(jobId, { dialog, toast, load, player });
    } catch (e) {
      toast(e.message, true);
      submit.disabled = false;
      submit.textContent = 'Apply & re-render locally';
    }
  };
}

function active(job) {
  return ['queued', 'downloading', 'analysing', 'rendering', 'waiting_for_agent'].includes(job.state);
}
