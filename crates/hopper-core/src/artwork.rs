use crate::Node;
use crate::model::valid_id;
use anyhow::{Result, ensure};
use std::path::{Path, PathBuf};

/// Extract embedded artwork from a local media file into `<data_dir>/artwork/<id>.jpg`.
/// Never modifies the source file. Safe to call repeatedly; skips if already cached.
#[cfg(not(target_os = "ios"))]
pub fn extract_embedded(source: &Path, dest_dir: &Path, id: &str) -> bool {
    if !valid_id(id) {
        return false;
    }
    let dest = dest_dir.join(format!("{id}.jpg"));
    if dest.is_file() && dest.metadata().is_ok_and(|m| m.len() > 0) {
        return true;
    }
    if crate::private_dir(dest_dir).is_err() {
        return false;
    }
    let Ok(temp) = tempfile::NamedTempFile::new_in(dest_dir) else {
        return false;
    };
    let temp_path = temp.path().to_path_buf();
    let status = std::process::Command::new(crate::media_tools::executable("ffmpeg"))
        .args([
            "-v",
            "quiet",
            "-y",
            "-protocol_whitelist",
            "file,pipe",
            "-i",
        ])
        .arg(source)
        .args([
            "-an",
            "-sn",
            "-dn",
            "-map",
            "0:v:0",
            "-frames:v",
            "1",
            "-vf",
            "scale='min(512,iw)':-2",
            "-q:v",
            "4",
            "-f",
            "mjpeg",
        ])
        .arg(&temp_path)
        .status();
    let ok = status.is_ok_and(|s| s.success())
        && std::fs::metadata(&temp_path).is_ok_and(|m| m.len() > 128 && m.len() <= 2_000_000);
    if !ok {
        return false;
    }
    match temp.persist_noclobber(&dest) {
        Ok(_) => true,
        Err(err) if err.error.kind() == std::io::ErrorKind::AlreadyExists => true,
        Err(_) => false,
    }
}

#[cfg(target_os = "ios")]
pub fn extract_embedded(_source: &Path, _dest_dir: &Path, _id: &str) -> bool {
    false
}

impl Node {
    pub(crate) fn artwork_dir(&self) -> PathBuf {
        self.0.dir.join("artwork")
    }

    pub fn has_cached_artwork(&self, id: &str) -> bool {
        if !valid_id(id) {
            return false;
        }
        let path = self.artwork_dir().join(format!("{id}.jpg"));
        path.is_file() && path.metadata().is_ok_and(|m| m.len() > 0)
    }

    pub(crate) async fn read_local_artwork(&self, id: &str) -> Result<Option<Vec<u8>>> {
        ensure!(valid_id(id), "invalid media ID");
        let cached = self.artwork_dir().join(format!("{id}.jpg"));
        if cached.is_file() {
            let bytes = tokio::fs::read(&cached).await?;
            if !bytes.is_empty() {
                return Ok(Some(bytes));
            }
        }
        // Lazily extract embedded artwork from a local media file if present.
        if let Some(local) = self.local_file(id)? {
            let dir = self.artwork_dir();
            let id_owned = id.to_owned();
            let path = local.path;
            let extracted =
                tokio::task::spawn_blocking(move || extract_embedded(&path, &dir, &id_owned))
                    .await
                    .unwrap_or(false);
            if extracted && cached.is_file() {
                return Ok(Some(tokio::fs::read(&cached).await?));
            }
        }
        Ok(None)
    }

    pub async fn read_artwork(&self, id: &str) -> Result<Option<Vec<u8>>> {
        if let Some(bytes) = self.read_local_artwork(id).await? {
            return Ok(Some(bytes));
        }
        // Try fetching artwork from a paired peer that holds this media item.
        let item = self.library()?.items.into_iter().find(|i| i.media.id == id);
        let Some(item) = item else { return Ok(None) };
        for source in item.sources.into_iter().filter(|s| !s.local) {
            let Some(peer) = self
                .0
                .store
                .get::<crate::model::Peer>("peer", &source.device_id)?
            else {
                continue;
            };
            let result = async {
                let (_, mut recv) = self
                    .request(
                        peer.address,
                        crate::wire::Request::Artwork { id: id.into() },
                    )
                    .await?;
                match tokio::time::timeout(
                    std::time::Duration::from_secs(8),
                    crate::wire::read_json(&mut recv),
                )
                .await??
                {
                    crate::wire::Response::Artwork { length }
                        if length > 0 && length <= 2_000_000 =>
                    {
                        let mut buf = vec![0u8; length as usize];
                        tokio::io::AsyncReadExt::read_exact(&mut recv, &mut buf).await?;
                        Ok::<_, anyhow::Error>(buf)
                    }
                    _ => anyhow::bail!("no artwork"),
                }
            }
            .await;
            if let Ok(bytes) = result {
                let dir = self.artwork_dir();
                if crate::private_dir(&dir).is_ok() {
                    let _ = tokio::fs::write(dir.join(format!("{id}.jpg")), &bytes).await;
                }
                return Ok(Some(bytes));
            }
        }
        Ok(None)
    }
}
