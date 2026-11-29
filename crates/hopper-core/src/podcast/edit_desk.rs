#[cfg(not(target_os = "ios"))]
use super::timeline;
use super::types::*;
use crate::{Node, model::*};
use anyhow::{Context, Result, ensure};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;

#[derive(Clone, Debug, Serialize)]
pub struct SegmentView {
    pub index: usize,
    pub start: f64,
    pub end: f64,
    pub kind: String,
    pub confidence: f64,
    pub reason: String,
    pub would_cut: bool,
    pub excluded: bool,
    pub active_cut: bool,
}

#[derive(Clone, Debug, Serialize)]
pub struct JobAnalysisView {
    pub job_id: String,
    pub episode_id: String,
    pub show_id: String,
    pub episode_title: String,
    pub show_title: String,
    pub state: String,
    pub message: String,
    pub source_duration: f64,
    pub removed_seconds: f64,
    pub original_id: Option<String>,
    pub output_id: Option<String>,
    pub options: CutOptions,
    pub segments: Vec<SegmentView>,
    pub timeline: Vec<super::timeline::Span>,
}

#[derive(Clone, Debug, Deserialize)]
pub struct RerenderInput {
    #[serde(default)]
    pub excluded_segments: Vec<usize>,
    #[serde(default)]
    pub fade_ms: Option<u32>,
    #[serde(default)]
    pub keep_promos: Option<bool>,
}

impl Node {
    /// Return timestamped transcript cues for a local media item (cleaned or original).
    pub fn transcript_for_item(&self, item_id: &str) -> Result<Vec<Cue>> {
        ensure!(valid_id(item_id), "invalid media ID");
        let jobs = self.0.store.all::<Job>("podcast_job")?;
        for job in jobs {
            if job.output_id.as_deref() == Some(item_id) && !job.cleaned_transcript.is_empty() {
                return Ok(job.cleaned_transcript);
            }
        }
        let episodes = self.0.store.all::<Episode>("podcast_episode")?;
        for ep in episodes {
            if (ep.original_id.as_deref() == Some(item_id)
                || ep.cleaned_id.as_deref() == Some(item_id))
                && !ep.transcript.is_empty()
            {
                return Ok(ep.transcript);
            }
        }
        Ok(vec![])
    }

    pub fn job_analysis(&self, job_id: &str) -> Result<JobAnalysisView> {
        let job = self
            .0
            .store
            .get::<Job>("podcast_job", job_id)?
            .context("job not found on this desktop")?;
        let analysis = job
            .analysis
            .as_ref()
            .context("this job does not have a completed analysis yet")?;
        let episode = self
            .0
            .store
            .get::<Episode>("podcast_episode", &job.episode_id)?;
        let show = self.0.store.get::<Show>("podcast_show", &job.show_id)?;
        let excluded: HashSet<usize> = job.excluded_segments.iter().copied().collect();
        let segments = analysis
            .segments
            .iter()
            .enumerate()
            .map(|(index, seg)| {
                let would_cut = seg.confidence >= job.options.minimum_confidence
                    && (seg.kind == "ad" || (seg.kind == "promo" && !job.options.keep_promos));
                let is_excluded = excluded.contains(&index);
                SegmentView {
                    index,
                    start: seg.start,
                    end: seg.end,
                    kind: seg.kind.clone(),
                    confidence: seg.confidence,
                    reason: seg.reason.clone(),
                    would_cut,
                    excluded: is_excluded,
                    active_cut: would_cut && !is_excluded,
                }
            })
            .collect();
        Ok(JobAnalysisView {
            job_id: job.id,
            episode_id: job.episode_id,
            show_id: job.show_id,
            episode_title: episode
                .as_ref()
                .map(|e| e.title.clone())
                .unwrap_or_default(),
            show_title: show.as_ref().map(|s| s.title.clone()).unwrap_or_default(),
            state: job.state,
            message: job.message,
            source_duration: analysis.duration,
            removed_seconds: job.removed_seconds,
            original_id: episode.and_then(|e| e.original_id),
            output_id: job.output_id,
            options: job.options,
            segments,
            timeline: job.timeline,
        })
    }

    /// Re-render a previously analyzed job locally with user-selected segment exclusions,
    /// without invoking any external LLM/agent again.
    #[cfg(not(target_os = "ios"))]
    pub async fn rerender_job(
        &self,
        job_id: &str,
        input: RerenderInput,
    ) -> Result<JobAnalysisView> {
        let mut job = self
            .0
            .store
            .get::<Job>("podcast_job", job_id)?
            .context("job not found on this desktop")?;
        ensure!(!job.active(), "wait for active processing to finish first");
        let base_analysis = job
            .analysis
            .clone()
            .context("job has no saved analysis to re-render")?;
        let episode = self
            .0
            .store
            .get::<Episode>("podcast_episode", &job.episode_id)?
            .context("episode not found")?;
        let source_id = episode
            .original_id
            .as_ref()
            .context("original audio is missing")?;
        let source = self
            .0
            .store
            .get::<LocalMedia>("local", source_id)?
            .context("original audio file is missing")?;
        ensure!(
            crate::import::available(&source),
            "original source file is unavailable"
        );

        let mut options = job.options.clone();
        if let Some(fade_ms) = input.fade_ms {
            options.fade_ms = fade_ms;
        }
        if let Some(keep_promos) = input.keep_promos {
            options.keep_promos = keep_promos;
        }
        options.validate()?;

        let excluded: HashSet<usize> = input.excluded_segments.iter().copied().collect();
        let mut adjusted = base_analysis.clone();
        for (idx, seg) in adjusted.segments.iter_mut().enumerate() {
            if excluded.contains(&idx) {
                seg.kind = "content".into();
            }
        }

        let measured = super::render::probe_duration(&source.path).await?;
        let spans = timeline::plan(&adjusted, &options, &source.media.id, measured)?;
        let clean_duration = timeline::duration(&spans);
        let removed_seconds = (measured - clean_duration).max(0.0);

        let work = self.0.dir.join("jobs").join(&job.id);
        crate::private_dir(&work)?;
        let mut cleaned = if removed_seconds < 0.001 {
            source.clone()
        } else {
            super::render::render(&source, &spans, options.fade_ms, &work).await?
        };
        cleaned.media.chapters = timeline::chapters(&episode.chapters, &spans, measured);
        cleaned.media.duration = Some(clean_duration);
        if removed_seconds >= 0.001 {
            let dest = self
                .0
                .dir
                .join("media")
                .join(format!("{}.m4a", cleaned.media.id));
            if !dest.exists() {
                tokio::fs::copy(&cleaned.path, &dest).await?;
                tokio::fs::File::open(&dest).await?.sync_all().await?;
            }
            cleaned.path = dest;
            cleaned.modified = crate::import::modified(&std::fs::metadata(&cleaned.path)?);
        }

        let _guard = self.0.podcast_commands.lock().await;
        self.0.store.put("local", &cleaned.media.id, &cleaned)?;
        let _download_guard = self.0.podcast_downloads.lock().await;
        let mut ep = self
            .0
            .store
            .get::<Episode>("podcast_episode", &episode.id)?
            .context("episode disappeared")?;
        ep.cleaned_id = Some(cleaned.media.id.clone());
        self.0.store.put("podcast_episode", &ep.id, &ep)?;

        job.options = options;
        job.excluded_segments = {
            let mut v: Vec<usize> = excluded.into_iter().collect();
            v.sort_unstable();
            v
        };
        job.timeline = spans;
        job.removed_seconds = removed_seconds;
        job.cleaned_chapter_document = episode
            .chapter_document
            .as_ref()
            .map(|d| timeline::chapter_document(d, &job.timeline, measured));
        job.cleaned_transcript = timeline::cues(&episode.transcript, &job.timeline);
        job.cleaned_soundbites = timeline::soundbites(&episode.soundbites, &job.timeline);
        job.output_id = Some(cleaned.media.id);
        job.state = "ready".into();
        job.message = if removed_seconds < 0.001 {
            "All cuts restored — original audio kept".into()
        } else {
            "Updated from Edit desk — original preserved".into()
        };
        job.updated_at = now();
        self.0.store.put("podcast_job", &job.id, &job)?;
        self.notify_change("library");
        self.job_analysis(job_id)
    }

    #[cfg(target_os = "ios")]
    pub async fn rerender_job(
        &self,
        _job_id: &str,
        _input: RerenderInput,
    ) -> Result<JobAnalysisView> {
        anyhow::bail!("Edit desk re-rendering runs on the owning desktop")
    }

    /// Generate a private cleaned RSS 2.0 XML feed for a locally owned show.
    pub fn cleaned_rss(&self, show_id: &str, base_url: &str) -> Result<String> {
        let show = self
            .0
            .store
            .get::<Show>("podcast_show", show_id)?
            .filter(|s| s.followed)
            .context("show not found on this desktop")?;
        let mut episodes: Vec<Episode> = self
            .0
            .store
            .all::<Episode>("podcast_episode")?
            .into_iter()
            .filter(|e| e.show_id == show_id)
            .collect();
        episodes.sort_by_key(|e| std::cmp::Reverse(e.published));

        let mut xml = String::from(
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n\
             <rss version=\"2.0\" xmlns:itunes=\"http://www.itunes.com/dtds/podcast-1.0.dtd\">\n\
             <channel>\n",
        );
        xml.push_str(&format!("<title>{}</title>\n", xml_escape(&show.title)));
        xml.push_str(&format!(
            "<description>{}</description>\n",
            xml_escape(&show.description)
        ));
        if !show.author.is_empty() {
            xml.push_str(&format!(
                "<itunes:author>{}</itunes:author>\n",
                xml_escape(&show.author)
            ));
        }
        if let Some(art) = &show.artwork_url {
            xml.push_str(&format!("<itunes:image href=\"{}\"/>\n", xml_escape(art)));
        }

        for ep in episodes {
            let Some(media_id) = ep.cleaned_id.as_deref().or(ep.original_id.as_deref()) else {
                continue;
            };
            let Some(local) = self.local_file(media_id)? else {
                continue;
            };
            let Ok(grant) = self.playback_grant(media_id) else {
                continue;
            };
            let url = format!("{base_url}/media/{media_id}?grant={grant}");
            let is_cleaned =
                ep.cleaned_id.as_deref() == Some(media_id) && ep.cleaned_id != ep.original_id;
            let title = if is_cleaned {
                format!("{} (Cleaned)", ep.title)
            } else {
                ep.title.clone()
            };
            xml.push_str("<item>\n");
            xml.push_str(&format!("<title>{}</title>\n", xml_escape(&title)));
            xml.push_str(&format!(
                "<guid isPermaLink=\"false\">{}</guid>\n",
                xml_escape(&ep.guid)
            ));
            if !ep.description.is_empty() {
                xml.push_str(&format!(
                    "<description>{}</description>\n",
                    xml_escape(&ep.description)
                ));
            }
            if ep.published > 0
                && let Some(dt) = chrono::DateTime::from_timestamp(ep.published, 0)
            {
                xml.push_str(&format!("<pubDate>{}</pubDate>\n", dt.to_rfc2822()));
            }
            if let Some(dur) = local.media.duration.or(ep.duration) {
                xml.push_str(&format!(
                    "<itunes:duration>{}</itunes:duration>\n",
                    dur.round() as u64
                ));
            }
            xml.push_str(&format!(
                "<enclosure url=\"{}\" length=\"{}\" type=\"{}\"/>\n",
                xml_escape(&url),
                local.media.bytes,
                xml_escape(&local.media.mime)
            ));
            xml.push_str("</item>\n");
        }
        xml.push_str("</channel>\n</rss>\n");
        Ok(xml)
    }
}

fn xml_escape(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for ch in input.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            c => out.push(c),
        }
    }
    out
}
