use crate::{Node, model::*};
use anyhow::{Context, Result, ensure};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;

#[derive(Clone, Debug, Deserialize)]
pub struct OverrideInput {
    pub title: Option<String>,
    pub creator: Option<String>,
    pub album: Option<String>,
    pub series: Option<String>,
    pub kind: Option<String>,
    #[serde(default)]
    pub tags: Vec<String>,
    #[serde(default)]
    pub archived: bool,
}

#[derive(Clone, Debug, Deserialize)]
pub struct ShelfInput {
    pub id: Option<String>,
    pub name: String,
    #[serde(default)]
    pub description: String,
    #[serde(default)]
    pub item_ids: Vec<String>,
}

#[derive(Clone, Debug, Deserialize)]
pub struct BookmarkInput {
    pub item_id: String,
    pub position: f64,
    #[serde(default)]
    pub note: String,
    #[serde(default)]
    pub quote: String,
}

#[derive(Clone, Debug, Deserialize)]
pub struct FillQueueInput {
    pub minutes: u32,
    #[serde(default)]
    pub kind: Option<String>,
    #[serde(default)]
    pub shelf_id: Option<String>,
    #[serde(default = "default_true")]
    pub unplayed_only: bool,
    #[serde(default)]
    pub include_podcasts: bool,
}

fn default_true() -> bool {
    true
}

#[derive(Clone, Debug, Serialize)]
pub struct FillQueueResult {
    pub item_ids: Vec<String>,
    pub total_seconds: f64,
    pub target_seconds: f64,
}

fn clean_opt(v: Option<String>) -> Option<String> {
    v.map(|s| s.trim().to_owned()).filter(|s| !s.is_empty())
}

fn clean_tags(tags: Vec<String>) -> Vec<String> {
    let mut seen = HashSet::new();
    let mut out = Vec::new();
    for raw in tags {
        let t = raw.trim().to_owned();
        if t.is_empty() || t.len() > 64 {
            continue;
        }
        let key = t.to_lowercase();
        if seen.insert(key) {
            out.push(t);
            if out.len() >= 32 {
                break;
            }
        }
    }
    out
}

impl Node {
    pub fn set_media_override(&self, item_id: &str, input: OverrideInput) -> Result<MediaOverride> {
        ensure!(valid_id(item_id), "invalid media ID");
        let revision = self.0.store.next_revision()?;
        let record = MediaOverride {
            item_id: item_id.to_owned(),
            title: clean_opt(input.title),
            creator: clean_opt(input.creator),
            album: clean_opt(input.album),
            series: clean_opt(input.series),
            kind: clean_opt(input.kind),
            tags: clean_tags(input.tags),
            archived: input.archived,
            revision,
            device_id: self.0.device.id.clone(),
            updated_at: now(),
        };
        ensure!(record.validate(), "invalid metadata override");
        self.0.store.put("media_override", item_id, &record)?;
        self.notify_change("library");
        Ok(record)
    }

    pub fn clear_media_override(&self, item_id: &str) -> Result<()> {
        ensure!(valid_id(item_id), "invalid media ID");
        let revision = self.0.store.next_revision()?;
        let record = MediaOverride {
            item_id: item_id.to_owned(),
            title: None,
            creator: None,
            album: None,
            series: None,
            kind: None,
            tags: vec![],
            archived: false,
            revision,
            device_id: self.0.device.id.clone(),
            updated_at: now(),
        };
        self.0.store.put("media_override", item_id, &record)?;
        self.notify_change("library");
        Ok(())
    }

    pub fn save_shelf(&self, input: ShelfInput) -> Result<Shelf> {
        let id = match input.id {
            Some(id) if !id.trim().is_empty() => id.trim().to_owned(),
            _ => format!("shelf_{}", &crate::random_secret()[..16])
                .replace('-', "_")
                .chars()
                .filter(|c| c.is_ascii_alphanumeric() || *c == '_')
                .collect(),
        };
        let mut seen = HashSet::new();
        let item_ids: Vec<String> = input
            .item_ids
            .into_iter()
            .filter(|i| valid_id(i) && seen.insert(i.clone()))
            .collect();
        let revision = self.0.store.next_revision()?;
        let shelf = Shelf {
            id: id.clone(),
            name: input.name.trim().to_owned(),
            description: input.description.trim().to_owned(),
            item_ids,
            deleted: false,
            revision,
            device_id: self.0.device.id.clone(),
            updated_at: now(),
        };
        ensure!(shelf.validate(), "invalid shelf");
        self.0.store.put("shelf", &id, &shelf)?;
        self.notify_change("library");
        Ok(shelf)
    }

    pub fn delete_shelf(&self, id: &str) -> Result<()> {
        let mut shelf = self
            .0
            .store
            .get::<Shelf>("shelf", id)?
            .context("shelf not found")?;
        shelf.deleted = true;
        shelf.item_ids.clear();
        shelf.revision = self.0.store.next_revision()?;
        shelf.device_id = self.0.device.id.clone();
        shelf.updated_at = now();
        self.0.store.put("shelf", id, &shelf)?;
        self.notify_change("library");
        Ok(())
    }

    pub fn update_shelf_item(&self, shelf_id: &str, item_id: &str, add: bool) -> Result<Shelf> {
        ensure!(valid_id(item_id), "invalid media ID");
        let mut shelf = self
            .0
            .store
            .get::<Shelf>("shelf", shelf_id)?
            .filter(|s| !s.deleted)
            .context("shelf not found")?;
        if add {
            if !shelf.item_ids.iter().any(|x| x == item_id) {
                shelf.item_ids.push(item_id.to_owned());
            }
        } else {
            shelf.item_ids.retain(|x| x != item_id);
        }
        shelf.revision = self.0.store.next_revision()?;
        shelf.device_id = self.0.device.id.clone();
        shelf.updated_at = now();
        ensure!(shelf.validate(), "invalid shelf");
        self.0.store.put("shelf", shelf_id, &shelf)?;
        self.notify_change("library");
        Ok(shelf)
    }

    pub fn add_bookmark(&self, input: BookmarkInput) -> Result<Bookmark> {
        ensure!(valid_id(&input.item_id), "invalid media ID");
        let id = format!("bm_{}", &crate::random_secret()[..16])
            .chars()
            .filter(|c| c.is_ascii_alphanumeric() || *c == '_')
            .collect::<String>();
        let revision = self.0.store.next_revision()?;
        let ts = now();
        let bm = Bookmark {
            id: id.clone(),
            item_id: input.item_id,
            position: input.position,
            note: input.note.trim().to_owned(),
            quote: input.quote.trim().to_owned(),
            deleted: false,
            revision,
            device_id: self.0.device.id.clone(),
            updated_at: ts,
            created_at: ts,
        };
        ensure!(bm.validate(), "invalid bookmark");
        self.0.store.put("bookmark", &id, &bm)?;
        self.notify_change("library");
        Ok(bm)
    }

    pub fn delete_bookmark(&self, id: &str) -> Result<()> {
        let mut bm = self
            .0
            .store
            .get::<Bookmark>("bookmark", id)?
            .context("bookmark not found")?;
        bm.deleted = true;
        bm.revision = self.0.store.next_revision()?;
        bm.device_id = self.0.device.id.clone();
        bm.updated_at = now();
        self.0.store.put("bookmark", id, &bm)?;
        self.notify_change("library");
        Ok(())
    }

    pub fn playback_prefs(&self) -> Result<PlaybackPrefs> {
        Ok(self.0.store.get("prefs", "playback")?.unwrap_or_default())
    }

    pub fn set_playback_prefs(&self, prefs: PlaybackPrefs) -> Result<PlaybackPrefs> {
        ensure!(prefs.validate(), "invalid playback preferences");
        self.0.store.put("prefs", "playback", &prefs)?;
        self.notify_change("library");
        Ok(prefs)
    }

    /// Pack an auto-built queue to fit a requested listening window (e.g. a 30-minute walk).
    pub fn fill_queue(&self, input: FillQueueInput) -> Result<FillQueueResult> {
        ensure!(
            (5..=720).contains(&input.minutes),
            "choose a duration between 5 and 720 minutes"
        );
        let target = f64::from(input.minutes) * 60.0;
        let slack = (target * 0.12).clamp(120.0, 600.0);
        let library = self.library()?;
        let shelf_items: Option<HashSet<String>> = input.shelf_id.as_deref().map(|sid| {
            library
                .shelves
                .iter()
                .find(|s| s.id == sid)
                .map(|s| s.item_ids.iter().cloned().collect())
                .unwrap_or_default()
        });
        let episode_media_ids: HashSet<String> = library
            .podcasts
            .episodes
            .iter()
            .flat_map(|e| [e.original_id.clone(), e.cleaned_id.clone()])
            .flatten()
            .collect();

        // Collect eligible candidates with their remaining playable seconds.
        let mut candidates: Vec<(&LibraryItem, f64)> = library
            .items
            .iter()
            .filter(|item| !item.archived)
            .filter(|item| item.sources.iter().any(|s| s.online))
            .filter(|item| {
                if let Some(ref allowed) = shelf_items {
                    allowed.contains(&item.media.id)
                } else {
                    true
                }
            })
            .filter(|item| {
                if let Some(ref k) = input.kind {
                    if k == "podcast" {
                        item.media.kind == "podcast" || episode_media_ids.contains(&item.media.id)
                    } else {
                        &item.media.kind == k
                    }
                } else {
                    input.include_podcasts
                        || shelf_items.is_some()
                        || (item.media.kind != "podcast"
                            && !episode_media_ids.contains(&item.media.id))
                }
            })
            .filter_map(|item| {
                if input.unplayed_only && item.progress.as_ref().is_some_and(|p| p.completed) {
                    return None;
                }
                let dur = item.media.duration.filter(|d| *d > 10.0)?;
                let pos = item
                    .progress
                    .as_ref()
                    .filter(|p| !p.completed)
                    .map_or(0.0, |p| p.position);
                let remaining = (dur - pos).max(0.0);
                (remaining > 10.0).then_some((item, remaining))
            })
            .collect();

        // Prefer in-progress items first, then shorter fits closest to remaining budget.
        candidates.sort_by(|(a, ra), (b, rb)| {
            let a_in_progress = a
                .progress
                .as_ref()
                .is_some_and(|p| p.position > 0.0 && !p.completed);
            let b_in_progress = b
                .progress
                .as_ref()
                .is_some_and(|p| p.position > 0.0 && !p.completed);
            b_in_progress
                .cmp(&a_in_progress)
                .then(b.media.added_at.cmp(&a.media.added_at))
                .then(rb.total_cmp(ra))
        });

        let mut picked = Vec::new();
        let mut total = 0.0;
        let mut used = HashSet::new();

        // First pass: greedily fit items that stay within target + slack.
        for (item, rem) in &candidates {
            if total + rem <= target + slack && used.insert(item.media.id.clone()) {
                picked.push(item.media.id.clone());
                total += rem;
                if total >= target * 0.92 {
                    break;
                }
            }
        }
        // If nothing fit under target+slack (e.g. only long audiobooks), pick the closest single item.
        if picked.is_empty()
            && let Some((best, rem)) = candidates
                .iter()
                .min_by(|(_, a), (_, b)| (a - target).abs().total_cmp(&(b - target).abs()))
        {
            picked.push(best.media.id.clone());
            total = *rem;
        }

        if !picked.is_empty() {
            let queue = Queue {
                current: picked.first().cloned(),
                items: picked.clone(),
            };
            self.set_queue(queue)?;
        }

        Ok(FillQueueResult {
            item_ids: picked,
            total_seconds: total,
            target_seconds: target,
        })
    }
}
