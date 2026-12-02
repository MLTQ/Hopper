pub mod artwork;
pub mod curation;
mod delivery_worker;
mod ffi;
pub mod folders;
pub mod home;
mod http;
pub mod import;
mod media;
#[cfg(not(target_os = "ios"))]
mod media_tools;
pub mod model;
mod peer;
mod peer_address;
mod playback_cache;
pub mod podcast;
pub mod search;
mod store;
mod wire;

use anyhow::{Context, Result};
use fs2::FileExt;
use iroh::{Endpoint, SecretKey};
use model::*;
use serde::{Deserialize, Serialize};
use std::{
    collections::{BTreeMap, HashMap},
    fs::{File, OpenOptions},
    path::PathBuf,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};
use store::Store;

#[derive(Clone)]
pub struct Config {
    pub data_dir: PathBuf,
    pub name: String,
    pub local_only: bool,
}

impl Config {
    /// Finder launches and non-interactive Linux sessions may have no HOSTNAME variable.
    pub fn desktop_name() -> String {
        let env_name = std::env::var("COMPUTERNAME")
            .or_else(|_| std::env::var("HOSTNAME"))
            .ok();
        let name = env_name.filter(|s| !s.trim().is_empty()).or_else(|| {
            let output = std::process::Command::new("hostname").output().ok()?;
            output
                .status
                .success()
                .then(|| String::from_utf8_lossy(&output.stdout).trim().to_owned())
        });
        name.filter(|s| !s.is_empty() && s.len() <= 100)
            .unwrap_or_else(|| "My desktop".into())
    }

    pub fn desktop(name: String) -> Result<Self> {
        let dir = directories::ProjectDirs::from("app", "Hopper", "Hopper")
            .context("could not locate application support directory")?;
        Ok(Self {
            data_dir: dir.data_local_dir().into(),
            name,
            local_only: false,
        })
    }
}

#[derive(Clone, Serialize, Deserialize)]
pub struct Hello {
    pub port: u16,
    pub token: String,
    pub device: Device,
}

impl Hello {
    pub fn url(&self) -> String {
        format!("http://127.0.0.1:{}/#{}", self.port, self.token)
    }
}

#[derive(Clone)]
pub struct Node(Arc<Inner>);

struct Inner {
    store: Store,
    folders: folders::SharedFolders,
    endpoint: Endpoint,
    device: Device,
    dir: PathBuf,
    token: String,
    artwork_token: String,
    events_token: String,
    feed_token: String,
    events: tokio::sync::broadcast::Sender<&'static str>,
    search_dirty: std::sync::atomic::AtomicBool,
    invites: Mutex<HashMap<String, Instant>>,
    grants: Mutex<HashMap<String, (String, Instant)>>,
    statuses: Mutex<HashMap<String, Option<String>>>,
    connections: tokio::sync::Mutex<HashMap<iroh::EndpointId, iroh::endpoint::Connection>>,
    refreshing: tokio::sync::Mutex<()>,
    downloads: tokio::sync::Mutex<()>,
    playback_cache: playback_cache::CacheLocks,
    imports: tokio::sync::Mutex<()>,
    shutdown: tokio_util::sync::CancellationToken,
    podcast_commands: tokio::sync::Mutex<()>,
    podcast_downloads: tokio::sync::Mutex<()>,
    index_categories: tokio::sync::OnceCell<Vec<podcast::directory::Category>>,
    podcast_wake: tokio::sync::Notify,
    episode_download_wake: tokio::sync::Notify,
    delivery_wake: tokio::sync::Notify,
    deliveries: tokio::sync::Mutex<()>,
    _lock: File,
}

pub fn random_secret() -> String {
    use base64::Engine;
    base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(rand::random::<[u8; 32]>())
}

pub fn private_dir(path: &std::path::Path) -> Result<()> {
    std::fs::create_dir_all(path)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o700))?;
    }
    Ok(())
}

impl Node {
    pub async fn start(config: Config) -> Result<(Self, Hello)> {
        anyhow::ensure!(
            !config.name.trim().is_empty() && config.name.len() <= 100,
            "device name must be 1–100 characters"
        );
        private_dir(&config.data_dir)?;
        private_dir(&config.data_dir.join("media"))?;
        let lock = OpenOptions::new()
            .create(true)
            .truncate(false)
            .read(true)
            .write(true)
            .open(config.data_dir.join("node.lock"))?;
        lock.try_lock_exclusive()
            .context("this Hopper library is already open in another process")?;
        let key_path = config.data_dir.join("identity.key");
        let key = if key_path.exists() {
            let bytes = std::fs::read(&key_path)?;
            SecretKey::from_bytes(
                &bytes
                    .try_into()
                    .map_err(|_| anyhow::anyhow!("invalid identity key; refusing to replace it"))?,
            )
        } else {
            use std::io::Write;
            let key = SecretKey::generate();
            let mut options = OpenOptions::new();
            options.write(true).create_new(true);
            #[cfg(unix)]
            {
                use std::os::unix::fs::OpenOptionsExt;
                options.mode(0o600);
            }
            let mut file = options.open(&key_path)?;
            file.write_all(&key.to_bytes())?;
            file.sync_all()?;
            key
        };
        let endpoint = peer_address::bind(key, config.local_only).await?;
        let device = Device {
            id: endpoint.id().to_string(),
            name: config.name,
        };
        let store = Store::open(&config.data_dir.join("library.sqlite"))?;
        let folders = folders::SharedFolders::open(&store)?;
        let (events, _) = tokio::sync::broadcast::channel(64);
        let node = Self(Arc::new(Inner {
            store,
            folders,
            endpoint,
            device: device.clone(),
            dir: config.data_dir,
            token: random_secret(),
            artwork_token: random_secret(),
            events_token: random_secret(),
            feed_token: random_secret(),
            events,
            search_dirty: std::sync::atomic::AtomicBool::new(true),
            invites: Mutex::new(HashMap::new()),
            grants: Mutex::new(HashMap::new()),
            statuses: Mutex::new(HashMap::new()),
            connections: Default::default(),
            refreshing: Default::default(),
            downloads: Default::default(),
            playback_cache: Default::default(),
            imports: Default::default(),
            shutdown: Default::default(),
            podcast_commands: Default::default(),
            podcast_downloads: Default::default(),
            index_categories: Default::default(),
            podcast_wake: Default::default(),
            episode_download_wake: Default::default(),
            delivery_wake: Default::default(),
            deliveries: Default::default(),
            _lock: lock,
        }));
        node.recover_playback_cache()?;
        node.start_accepting();
        node.start_folder_scans();
        node.start_podcasts();
        node.start_episode_downloads();
        node.start_deliveries();
        let port = http::serve(node.clone()).await?;
        let hello = Hello {
            port,
            token: node.0.token.clone(),
            device,
        };
        let weak = Arc::downgrade(&node.0);
        tokio::spawn(async move {
            loop {
                tokio::time::sleep(Duration::from_secs(15)).await;
                let Some(inner) = weak.upgrade() else { break };
                if inner.endpoint.is_closed() {
                    break;
                }
                let node = Node(inner);
                let _ = node.refresh().await;
                let _ = node.prune_playback_cache(now());
            }
        });
        Ok((node, hello))
    }

    pub async fn close(&self) {
        self.0.shutdown.cancel();
        self.0.endpoint.close().await;
    }

    pub(crate) fn notify_change(&self, topic: &'static str) {
        self.0
            .search_dirty
            .store(true, std::sync::atomic::Ordering::Release);
        let _ = self.0.events.send(topic);
    }

    pub fn snapshot(&self) -> Result<Snapshot> {
        let items = self
            .local_files()?
            .into_iter()
            .filter(import::available)
            .filter(|l| !import::is_hidden_media(&l.media.filename, &l.media.folder))
            .map(|mut l| {
                if l.media.file_created_at == 0 {
                    l.media.file_created_at = std::fs::metadata(&l.path)
                        .ok()
                        .map(|m| import::created_at(&m))
                        .unwrap_or(l.modified / 1_000_000_000);
                }
                l.media
            })
            .collect();
        Ok(Snapshot {
            device: self.0.device.clone(),
            items,
            progress: self.0.store.all("progress")?,
            podcasts: self.podcast_catalogue()?.for_sharing(),
            overrides: self.0.store.all("media_override")?,
            shelves: self.0.store.all("shelf")?,
            bookmarks: self.0.store.all("bookmark")?,
        })
    }

    pub fn library(&self) -> Result<Library> {
        let statuses = self.0.statuses.lock().unwrap().clone();
        let mut podcasts = self.podcast_catalogue()?.for_sharing();
        podcasts.hosts.push(podcast::Host {
            device: self.0.device.clone(),
            online: true,
            desktop: podcasts.desktop,
            agent_available: podcasts.agent_available,
        });
        let mut items = BTreeMap::<String, LibraryItem>::new();
        for mut local in self.local_files()? {
            if import::is_hidden_media(&local.media.filename, &local.media.folder) {
                continue;
            }
            let online = import::available(&local);
            if local.media.file_created_at == 0 {
                local.media.file_created_at = std::fs::metadata(&local.path)
                    .ok()
                    .map(|m| import::created_at(&m))
                    .unwrap_or(local.modified / 1_000_000_000);
            }
            if !local.media.has_artwork && self.has_cached_artwork(&local.media.id) {
                local.media.has_artwork = true;
            }
            let source = Source {
                device_id: self.0.device.id.clone(),
                name: self.0.device.name.clone(),
                local: true,
                online,
            };
            items.insert(
                local.media.id.clone(),
                LibraryItem {
                    automatic_download: self.is_playback_copy(&local),
                    media: local.media,
                    sources: vec![source],
                    progress: None,
                    tags: vec![],
                    series: String::new(),
                    archived: false,
                    has_override: false,
                    bookmark_count: 0,
                    has_transcript: false,
                },
            );
        }
        let peers: Vec<Peer> = self.0.store.all("peer")?;
        for peer in &peers {
            if let Some(snapshot) = self.0.store.get::<Snapshot>("snapshot", &peer.device.id)? {
                podcasts.hosts.push(podcast::Host {
                    device: peer.device.clone(),
                    online: statuses.get(&peer.device.id).is_some_and(Option::is_none),
                    desktop: snapshot.podcasts.desktop,
                    agent_available: snapshot.podcasts.agent_available,
                });
                podcasts.shows.extend(
                    snapshot
                        .podcasts
                        .shows
                        .into_iter()
                        .filter(|s| s.owner.id == peer.device.id),
                );
                podcasts.episodes.extend(snapshot.podcasts.episodes);
                podcasts.jobs.extend(snapshot.podcasts.jobs);
                podcasts.downloads.extend(snapshot.podcasts.downloads);
                for media in snapshot.items {
                    if import::is_hidden_media(&media.filename, &media.folder) {
                        continue;
                    }
                    let source = Source {
                        device_id: peer.device.id.clone(),
                        name: peer.device.name.clone(),
                        local: false,
                        online: statuses.get(&peer.device.id).is_some_and(Option::is_none),
                    };
                    items
                        .entry(media.id.clone())
                        .and_modify(|item| {
                            if item.media.folder.is_empty() {
                                item.media.folder.clone_from(&media.folder);
                            }
                            if media.has_artwork {
                                item.media.has_artwork = true;
                            }
                            if media.file_created_at > 0
                                && (item.media.file_created_at == 0
                                    || media.file_created_at < item.media.file_created_at)
                            {
                                item.media.file_created_at = media.file_created_at;
                            }
                        })
                        .or_insert_with(|| LibraryItem {
                            automatic_download: false,
                            media,
                            sources: vec![],
                            progress: None,
                            tags: vec![],
                            series: String::new(),
                            archived: false,
                            has_override: false,
                            bookmark_count: 0,
                            has_transcript: false,
                        })
                        .sources
                        .push(source);
                }
            }
        }
        for p in self.0.store.all::<Progress>("progress")? {
            if let Some(item) = items.get_mut(&p.item_id) {
                item.progress = Some(p);
            }
        }
        for ov in self.0.store.all::<MediaOverride>("media_override")? {
            if let Some(item) = items.get_mut(&ov.item_id) {
                let mut touched = false;
                if let Some(t) = ov.title {
                    item.media.title = t;
                    touched = true;
                }
                if let Some(c) = ov.creator {
                    item.media.creator = c;
                    touched = true;
                }
                if let Some(a) = ov.album {
                    item.media.album = a;
                    touched = true;
                }
                if let Some(s) = ov.series {
                    item.series = s;
                    touched = true;
                }
                if let Some(k) = ov.kind {
                    item.media.kind = k;
                    touched = true;
                }
                if !ov.tags.is_empty() {
                    item.tags = ov.tags;
                    touched = true;
                }
                if ov.archived {
                    item.archived = true;
                    touched = true;
                }
                item.has_override = touched;
            }
        }
        let mut bookmarks: Vec<Bookmark> = self
            .0
            .store
            .all::<Bookmark>("bookmark")?
            .into_iter()
            .filter(|b| !b.deleted)
            .collect();
        bookmarks.sort_by_key(|b| std::cmp::Reverse(b.created_at));
        for bm in &bookmarks {
            if let Some(item) = items.get_mut(&bm.item_id) {
                item.bookmark_count += 1;
            }
        }
        // Mark items that have local or publisher transcripts available.
        for ep in &podcasts.episodes {
            if ep.transcript_url.is_some()
                && let Some(id) = &ep.original_id
                && ep.cleaned_id.as_deref() != Some(id.as_str())
                && let Some(item) = items.get_mut(id)
            {
                item.has_transcript = true;
            }
        }
        for ep in self
            .0
            .store
            .all::<podcast::Episode>("podcast_episode")
            .unwrap_or_default()
        {
            if !ep.transcript.is_empty() {
                if let Some(id) = &ep.original_id
                    && let Some(item) = items.get_mut(id)
                {
                    item.has_transcript = true;
                }
                if let Some(id) = &ep.cleaned_id
                    && let Some(item) = items.get_mut(id)
                {
                    item.has_transcript = true;
                }
            }
        }
        for job in self
            .0
            .store
            .all::<podcast::Job>("podcast_job")
            .unwrap_or_default()
        {
            if !job.cleaned_transcript.is_empty()
                && let Some(id) = &job.output_id
                && let Some(item) = items.get_mut(id)
            {
                item.has_transcript = true;
            }
        }
        let mut shelves: Vec<Shelf> = self
            .0
            .store
            .all::<Shelf>("shelf")?
            .into_iter()
            .filter(|s| !s.deleted)
            .collect();
        shelves.sort_by_key(|a| a.name.to_lowercase());
        let mut items: Vec<_> = items.into_values().collect();
        items.sort_by(|a, b| {
            a.media.folder.cmp(&b.media.folder).then(
                a.media
                    .title
                    .to_lowercase()
                    .cmp(&b.media.title.to_lowercase()),
            )
        });
        podcasts.sort_by_latest_episode();
        Ok(Library {
            device: self.0.device.clone(),
            home: self.home_device()?,
            deliveries: self.deliveries()?,
            podcasts,
            items,
            queue: self.0.store.get("queue", "current")?.unwrap_or_default(),
            shelves,
            bookmarks,
            prefs: self.playback_prefs()?,
            artwork_token: self.0.artwork_token.clone(),
            events_token: self.0.events_token.clone(),
            feed_token: self.0.feed_token.clone(),
            peers: peers
                .into_iter()
                .map(|p| PeerStatus {
                    online: statuses.get(&p.device.id).is_some_and(Option::is_none),
                    error: statuses.get(&p.device.id).cloned().flatten(),
                    device: p.device,
                })
                .collect(),
        })
    }

    pub async fn import(&self, paths: Vec<PathBuf>) -> Result<ImportReport> {
        let _guard = self.0.imports.lock().await;
        let node = self.clone();
        let mut report =
            tokio::task::spawn_blocking(move || import::import_paths(&node.0.store, &paths))
                .await?;
        if let Err(error) = self.send_imports_home(&report.item_ids).await {
            report.errors.push(format!(
                "Imported locally, but could not queue for Home: {error}"
            ));
        }
        self.notify_change("library");
        Ok(report)
    }

    pub fn set_queue(&self, queue: Queue) -> Result<()> {
        anyhow::ensure!(
            queue.items.len() <= 10000 && queue.items.iter().all(|id| valid_id(id)),
            "invalid queue"
        );
        anyhow::ensure!(
            queue
                .current
                .as_ref()
                .is_none_or(|id| queue.items.contains(id)),
            "current item must be in queue"
        );
        self.0.store.put("queue", "current", &queue)?;
        self.notify_change("queue");
        Ok(())
    }

    pub fn set_progress(
        &self,
        id: &str,
        position: f64,
        duration: Option<f64>,
        completed: bool,
    ) -> Result<Progress> {
        let progress =
            self.0
                .store
                .progress(id, &self.0.device.id, position, duration, completed)?;
        if completed {
            self.prune_playback_copy(id, now())?;
        }
        self.notify_change("progress");
        Ok(progress)
    }
}
