use crate::{
    Node,
    model::*,
    podcast::types::{Cue, Episode, Job},
    store::SearchDoc,
};
use anyhow::Result;
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::sync::atomic::Ordering;

#[derive(Clone, Debug, Deserialize)]
pub struct SearchQuery {
    pub query: String,
    #[serde(default)]
    pub spoiler_safe: bool,
    #[serde(default)]
    pub kind: Option<String>,
    #[serde(default)]
    pub shelf_id: Option<String>,
    #[serde(default)]
    pub limit: Option<usize>,
}

#[derive(Clone, Debug, Serialize)]
pub struct SearchHit {
    pub item_id: String,
    pub source_type: String,
    pub timestamp: f64,
    pub title: String,
    pub subtitle: String,
    pub snippet: String,
    pub kind: String,
}

#[derive(Clone, Debug, Serialize)]
pub struct SearchResponse {
    pub hits: Vec<SearchHit>,
    pub spoiler_filtered: usize,
}

/// Sanitize arbitrary user input into a safe FTS5 prefix-AND query.
pub(crate) fn fts_query(raw: &str) -> Option<String> {
    let tokens: Vec<String> = raw
        .split_whitespace()
        .map(|part| {
            part.chars()
                .filter(|c| c.is_alphanumeric() || *c == '\'' || *c == '-')
                .collect::<String>()
        })
        .filter(|t| !t.is_empty())
        .take(12)
        .map(|t| format!("\"{}\"*", t.replace('"', "")))
        .collect();
    if tokens.is_empty() {
        None
    } else {
        Some(tokens.join(" AND "))
    }
}

impl Node {
    pub fn rebuild_search_index(&self) -> Result<()> {
        let library = self.library()?;
        let mut docs = Vec::new();
        let mut titles = HashMap::new();

        for item in &library.items {
            titles.insert(item.media.id.clone(), item.media.title.clone());
            let body = [
                item.media.creator.as_str(),
                item.media.album.as_str(),
                item.series.as_str(),
                item.media.folder.as_str(),
                item.media.filename.as_str(),
                &item.tags.join(" "),
            ]
            .into_iter()
            .filter(|s| !s.is_empty())
            .collect::<Vec<_>>()
            .join(" · ");
            docs.push(SearchDoc {
                item_id: item.media.id.clone(),
                source_type: "media".into(),
                timestamp: 0.0,
                title: item.media.title.clone(),
                body,
            });
            for chapter in &item.media.chapters {
                if !chapter.hidden && !chapter.title.trim().is_empty() {
                    docs.push(SearchDoc {
                        item_id: item.media.id.clone(),
                        source_type: "chapter".into(),
                        timestamp: chapter.start,
                        title: item.media.title.clone(),
                        body: chapter.title.clone(),
                    });
                }
            }
        }

        for bm in &library.bookmarks {
            let text = [bm.note.as_str(), bm.quote.as_str()]
                .into_iter()
                .filter(|s| !s.is_empty())
                .collect::<Vec<_>>()
                .join(" — ");
            if !text.is_empty() {
                docs.push(SearchDoc {
                    item_id: bm.item_id.clone(),
                    source_type: "bookmark".into(),
                    timestamp: bm.position,
                    title: titles
                        .get(&bm.item_id)
                        .cloned()
                        .unwrap_or_else(|| "Bookmark".into()),
                    body: text,
                });
            }
        }

        // Index full local podcast transcripts (cleaned preferred for cleaned_id, original for original_id).
        let episodes = self
            .0
            .store
            .all::<Episode>("podcast_episode")
            .unwrap_or_default();
        let jobs = self.0.store.all::<Job>("podcast_job").unwrap_or_default();
        let mut cleaned_by_output: HashMap<String, Vec<Cue>> = HashMap::new();
        for job in jobs {
            if let Some(out) = job.output_id
                && !job.cleaned_transcript.is_empty()
            {
                cleaned_by_output.insert(out, job.cleaned_transcript);
            }
        }
        for ep in episodes {
            let target_id = ep.cleaned_id.as_deref().or(ep.original_id.as_deref());
            if let Some(media_id) = target_id {
                if !ep.description.trim().is_empty() {
                    docs.push(SearchDoc {
                        item_id: media_id.to_owned(),
                        source_type: "episode".into(),
                        timestamp: 0.0,
                        title: ep.title.clone(),
                        body: ep.description.chars().take(2000).collect(),
                    });
                }
                let cues: &[Cue] = if let Some(cleaned) = ep
                    .cleaned_id
                    .as_deref()
                    .and_then(|cid| cleaned_by_output.get(cid))
                {
                    cleaned
                } else {
                    &ep.transcript
                };
                for cue in cues {
                    if !cue.text.trim().is_empty() {
                        docs.push(SearchDoc {
                            item_id: media_id.to_owned(),
                            source_type: "transcript".into(),
                            timestamp: cue.start,
                            title: ep.title.clone(),
                            body: cue.text.clone(),
                        });
                    }
                }
            }
        }

        self.0.store.replace_search_index(&docs)?;
        self.0.search_dirty.store(false, Ordering::Release);
        Ok(())
    }

    pub fn search(&self, input: SearchQuery) -> Result<SearchResponse> {
        let Some(expr) = fts_query(&input.query) else {
            return Ok(SearchResponse {
                hits: vec![],
                spoiler_filtered: 0,
            });
        };
        if self.0.search_dirty.load(Ordering::Acquire) {
            self.rebuild_search_index()?;
        }
        let library = self.library()?;
        let items_by_id: HashMap<&str, &LibraryItem> = library
            .items
            .iter()
            .map(|i| (i.media.id.as_str(), i))
            .collect();
        let shelf_allowed: Option<HashSet<&str>> = input.shelf_id.as_deref().map(|sid| {
            library
                .shelves
                .iter()
                .find(|s| s.id == sid)
                .map(|s| s.item_ids.iter().map(String::as_str).collect())
                .unwrap_or_default()
        });

        let limit = input.limit.unwrap_or(40).clamp(1, 100);
        let raw_hits = self.0.store.query_search(&expr, limit * 4)?;
        let mut hits = Vec::new();
        let mut spoiler_filtered = 0usize;

        for hit in raw_hits {
            let Some(item) = items_by_id.get(hit.item_id.as_str()) else {
                continue;
            };
            if let Some(ref k) = input.kind
                && &item.media.kind != k
            {
                continue;
            }
            if let Some(ref allowed) = shelf_allowed
                && !allowed.contains(hit.item_id.as_str())
            {
                continue;
            }
            if input.spoiler_safe && matches!(hit.source_type.as_str(), "transcript" | "chapter") {
                let allowed_until = match &item.progress {
                    Some(p) if p.completed => f64::INFINITY,
                    Some(p) if p.position > 0.0 => p.position + 5.0,
                    _ => -1.0,
                };
                if hit.timestamp > allowed_until {
                    spoiler_filtered += 1;
                    continue;
                }
            }
            let subtitle = if !item.media.creator.is_empty() {
                item.media.creator.clone()
            } else if !item.series.is_empty() {
                item.series.clone()
            } else {
                item.media.folder.clone()
            };
            hits.push(SearchHit {
                item_id: hit.item_id,
                source_type: hit.source_type,
                timestamp: hit.timestamp,
                title: item.media.title.clone(),
                subtitle,
                snippet: hit.snippet,
                kind: item.media.kind.clone(),
            });
            if hits.len() >= limit {
                break;
            }
        }

        Ok(SearchResponse {
            hits,
            spoiler_filtered,
        })
    }
}
