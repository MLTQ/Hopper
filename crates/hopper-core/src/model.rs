use iroh::EndpointAddr;
use serde::{Deserialize, Serialize};
use std::path::PathBuf;

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct Chapter {
    pub title: String,
    pub start: f64,
    pub end: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub artwork_url: Option<String>,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub hidden: bool,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Media {
    pub id: String,
    pub title: String,
    pub creator: String,
    pub album: String,
    pub kind: String,
    pub filename: String,
    pub folder: String,
    pub mime: String,
    pub bytes: u64,
    pub duration: Option<f64>,
    pub chapters: Vec<Chapter>,
    #[serde(default)]
    pub has_artwork: bool,
    #[serde(default)]
    pub added_at: u64,
    #[serde(default)]
    pub file_created_at: u64,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct LocalMedia {
    pub media: Media,
    pub path: PathBuf,
    pub modified: u64,
    pub managed: bool,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Device {
    pub id: String,
    pub name: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Peer {
    pub device: Device,
    pub address: EndpointAddr,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct Progress {
    pub item_id: String,
    pub position: f64,
    pub duration: Option<f64>,
    pub completed: bool,
    pub revision: u64,
    pub device_id: String,
    pub updated_at: u64,
}

impl Progress {
    pub fn newer_than(&self, other: &Self) -> bool {
        (self.revision, &self.device_id) > (other.revision, &other.device_id)
    }
    pub fn validate(&self) -> bool {
        valid_id(&self.item_id)
            && self.position.is_finite()
            && self.position >= 0.0
            && self.duration.is_none_or(|v| v.is_finite() && v >= 0.0)
            && self.device_id.len() <= 128
            && self.revision < u64::MAX
    }
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct MediaOverride {
    pub item_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub creator: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub album: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub series: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub kind: Option<String>,
    #[serde(default)]
    pub tags: Vec<String>,
    #[serde(default)]
    pub archived: bool,
    pub revision: u64,
    pub device_id: String,
    pub updated_at: u64,
}

impl MediaOverride {
    pub fn newer_than(&self, other: &Self) -> bool {
        (self.revision, &self.device_id) > (other.revision, &other.device_id)
    }
    pub fn validate(&self) -> bool {
        valid_id(&self.item_id)
            && self.title.as_deref().is_none_or(|s| s.len() <= 512)
            && self.creator.as_deref().is_none_or(|s| s.len() <= 512)
            && self.album.as_deref().is_none_or(|s| s.len() <= 512)
            && self.series.as_deref().is_none_or(|s| s.len() <= 512)
            && self
                .kind
                .as_deref()
                .is_none_or(|k| matches!(k, "audio" | "audiobook" | "video" | "podcast"))
            && self.tags.len() <= 32
            && self
                .tags
                .iter()
                .all(|t| !t.trim().is_empty() && t.len() <= 64)
            && self.device_id.len() <= 128
            && self.revision < u64::MAX
    }
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct Shelf {
    pub id: String,
    pub name: String,
    #[serde(default)]
    pub description: String,
    #[serde(default)]
    pub item_ids: Vec<String>,
    #[serde(default)]
    pub deleted: bool,
    pub revision: u64,
    pub device_id: String,
    pub updated_at: u64,
}

impl Shelf {
    pub fn newer_than(&self, other: &Self) -> bool {
        (self.revision, &self.device_id) > (other.revision, &other.device_id)
    }
    pub fn validate(&self) -> bool {
        !self.id.is_empty()
            && self.id.len() <= 64
            && self
                .id
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
            && (self.deleted || (!self.name.trim().is_empty() && self.name.len() <= 120))
            && self.description.len() <= 500
            && self.item_ids.len() <= 5000
            && self.item_ids.iter().all(|id| valid_id(id))
            && self.device_id.len() <= 128
            && self.revision < u64::MAX
    }
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct Bookmark {
    pub id: String,
    pub item_id: String,
    pub position: f64,
    #[serde(default)]
    pub note: String,
    #[serde(default)]
    pub quote: String,
    #[serde(default)]
    pub deleted: bool,
    pub revision: u64,
    pub device_id: String,
    pub updated_at: u64,
    pub created_at: u64,
}

impl Bookmark {
    pub fn newer_than(&self, other: &Self) -> bool {
        (self.revision, &self.device_id) > (other.revision, &other.device_id)
    }
    pub fn validate(&self) -> bool {
        !self.id.is_empty()
            && self.id.len() <= 64
            && self
                .id
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
            && valid_id(&self.item_id)
            && self.position.is_finite()
            && self.position >= 0.0
            && self.note.len() <= 2000
            && self.quote.len() <= 2000
            && self.device_id.len() <= 128
            && self.revision < u64::MAX
    }
}

#[derive(Clone, Debug, Serialize, Deserialize, Default, PartialEq)]
pub struct PlaybackPrefs {
    #[serde(default)]
    pub default_rate: Option<f64>,
    #[serde(default)]
    pub kind_rates: std::collections::BTreeMap<String, f64>,
    #[serde(default)]
    pub show_rates: std::collections::BTreeMap<String, f64>,
    #[serde(default)]
    pub skip_back: Option<u32>,
    #[serde(default)]
    pub skip_forward: Option<u32>,
}

impl PlaybackPrefs {
    pub fn validate(&self) -> bool {
        let rate_ok = |r: f64| r.is_finite() && (0.5..=3.0).contains(&r);
        self.default_rate.is_none_or(rate_ok)
            && self.kind_rates.len() <= 16
            && self.kind_rates.values().copied().all(rate_ok)
            && self.show_rates.len() <= 500
            && self.show_rates.values().copied().all(rate_ok)
            && self.skip_back.is_none_or(|s| (5..=120).contains(&s))
            && self.skip_forward.is_none_or(|s| (5..=120).contains(&s))
    }
}

#[derive(Clone, Debug, Serialize, Deserialize, Default)]
pub struct Queue {
    pub items: Vec<String>,
    pub current: Option<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Snapshot {
    pub device: Device,
    pub items: Vec<Media>,
    pub progress: Vec<Progress>,
    #[serde(default)]
    pub podcasts: crate::podcast::Catalogue,
    #[serde(default)]
    pub overrides: Vec<MediaOverride>,
    #[serde(default)]
    pub shelves: Vec<Shelf>,
    #[serde(default)]
    pub bookmarks: Vec<Bookmark>,
}

#[derive(Clone, Debug, Serialize)]
pub struct Source {
    pub device_id: String,
    pub name: String,
    pub local: bool,
    pub online: bool,
}

#[derive(Clone, Debug, Serialize)]
pub struct LibraryItem {
    pub automatic_download: bool,
    #[serde(flatten)]
    pub media: Media,
    pub sources: Vec<Source>,
    pub progress: Option<Progress>,
    #[serde(default)]
    pub tags: Vec<String>,
    #[serde(default)]
    pub series: String,
    #[serde(default)]
    pub archived: bool,
    #[serde(default)]
    pub has_override: bool,
    #[serde(default)]
    pub bookmark_count: usize,
    #[serde(default)]
    pub has_transcript: bool,
}

#[derive(Clone, Debug, Serialize)]
pub struct PeerStatus {
    #[serde(flatten)]
    pub device: Device,
    pub online: bool,
    pub error: Option<String>,
}

#[derive(Clone, Debug, Serialize)]
pub struct Library {
    pub home: Option<Device>,
    pub deliveries: Vec<crate::home::Delivery>,
    pub device: Device,
    pub items: Vec<LibraryItem>,
    pub peers: Vec<PeerStatus>,
    pub queue: Queue,
    pub podcasts: crate::podcast::Catalogue,
    #[serde(default)]
    pub shelves: Vec<Shelf>,
    #[serde(default)]
    pub bookmarks: Vec<Bookmark>,
    #[serde(default)]
    pub prefs: PlaybackPrefs,
    #[serde(default)]
    pub artwork_token: String,
    #[serde(default)]
    pub events_token: String,
    #[serde(default)]
    pub feed_token: String,
}

#[derive(Clone, Debug, Serialize, Default)]
pub struct ImportReport {
    pub item_ids: Vec<String>,
    pub added: usize,
    pub skipped: usize,
    pub errors: Vec<String>,
}

pub fn valid_id(id: &str) -> bool {
    id.len() == 64
        && id
            .bytes()
            .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
}

pub fn now() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}
