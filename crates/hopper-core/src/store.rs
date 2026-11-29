mod imported_folders;

use crate::model::{Bookmark, MediaOverride, Progress, Shelf, now};
use anyhow::{Result, bail};
use rusqlite::{Connection, OptionalExtension, params};
use serde::{Serialize, de::DeserializeOwned};
use std::{path::Path, sync::Mutex};

pub struct Store(Mutex<Connection>);

#[derive(Clone, Debug)]
pub struct SearchDoc {
    pub item_id: String,
    pub source_type: String,
    pub timestamp: f64,
    pub title: String,
    pub body: String,
}

#[derive(Clone, Debug, Serialize)]
pub struct FtsHit {
    pub item_id: String,
    pub source_type: String,
    pub timestamp: f64,
    pub title: String,
    pub snippet: String,
}

impl Store {
    pub fn open(path: &Path) -> Result<Self> {
        let mut c = Connection::open(path)?;
        c.execute_batch("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL;
            CREATE TABLE IF NOT EXISTS records(kind TEXT NOT NULL, key TEXT NOT NULL, value TEXT NOT NULL,
            PRIMARY KEY(kind,key));
            CREATE VIRTUAL TABLE IF NOT EXISTS search_fts USING fts5(
                item_id UNINDEXED,
                source_type UNINDEXED,
                timestamp UNINDEXED,
                title,
                body,
                tokenize='unicode61'
            );")?;
        imported_folders::initialize(&mut c)?;
        Ok(Self(Mutex::new(c)))
    }
    pub fn get<T: DeserializeOwned>(&self, kind: &str, key: &str) -> Result<Option<T>> {
        let c = self.0.lock().unwrap();
        let value: Option<String> = c
            .query_row(
                "SELECT value FROM records WHERE kind=?1 AND key=?2",
                params![kind, key],
                |r| r.get(0),
            )
            .optional()?;
        value.map(|s| Ok(serde_json::from_str(&s)?)).transpose()
    }
    pub fn all<T: DeserializeOwned>(&self, kind: &str) -> Result<Vec<T>> {
        let c = self.0.lock().unwrap();
        let mut q = c.prepare("SELECT value FROM records WHERE kind=?1 ORDER BY key")?;
        q.query_map([kind], |r| r.get::<_, String>(0))?
            .map(|s| Ok(serde_json::from_str(&s?)?))
            .collect()
    }
    pub fn put(&self, kind: &str, key: &str, value: &impl Serialize) -> Result<()> {
        self.0.lock().unwrap().execute(
            "INSERT OR REPLACE INTO records VALUES(?1,?2,?3)",
            params![kind, key, serde_json::to_string(value)?],
        )?;
        Ok(())
    }
    pub fn remove(&self, kind: &str, key: &str) -> Result<()> {
        self.0.lock().unwrap().execute(
            "DELETE FROM records WHERE kind=?1 AND key=?2",
            params![kind, key],
        )?;
        Ok(())
    }
    pub fn update<T: DeserializeOwned + Serialize>(
        &self,
        kind: &str,
        key: &str,
        change: impl FnOnce(Option<T>) -> Result<T>,
    ) -> Result<T> {
        let c = self.0.lock().unwrap();
        let old: Option<String> = c
            .query_row(
                "SELECT value FROM records WHERE kind=?1 AND key=?2",
                params![kind, key],
                |r| r.get(0),
            )
            .optional()?;
        let value = change(old.map(|s| serde_json::from_str(&s)).transpose()?)?;
        c.execute(
            "INSERT OR REPLACE INTO records VALUES(?1,?2,?3)",
            params![kind, key, serde_json::to_string(&value)?],
        )?;
        Ok(value)
    }
    pub fn progress(
        &self,
        id: &str,
        device: &str,
        position: f64,
        duration: Option<f64>,
        completed: bool,
    ) -> Result<Progress> {
        let mut c = self.0.lock().unwrap();
        let tx = c.transaction()?;
        let clock: String = tx
            .query_row(
                "SELECT value FROM records WHERE kind='meta' AND key='clock'",
                [],
                |r| r.get(0),
            )
            .optional()?
            .unwrap_or_else(|| "0".into());
        let p = Progress {
            item_id: id.into(),
            position,
            duration,
            completed,
            revision: clock
                .parse::<u64>()?
                .checked_add(1)
                .ok_or_else(|| anyhow::anyhow!("revision exhausted"))?,
            device_id: device.into(),
            updated_at: now(),
        };
        if !p.validate() {
            bail!("invalid playback progress");
        }
        tx.execute(
            "INSERT OR REPLACE INTO records VALUES('progress',?1,?2)",
            params![id, serde_json::to_string(&p)?],
        )?;
        tx.execute(
            "INSERT OR REPLACE INTO records VALUES('meta','clock',?1)",
            [p.revision.to_string()],
        )?;
        tx.commit()?;
        Ok(p)
    }
    pub fn merge_progress(&self, records: &[Progress]) -> Result<()> {
        let mut c = self.0.lock().unwrap();
        let tx = c.transaction()?;
        let clock: String = tx
            .query_row(
                "SELECT value FROM records WHERE kind='meta' AND key='clock'",
                [],
                |r| r.get(0),
            )
            .optional()?
            .unwrap_or_else(|| "0".into());
        let mut clock = clock.parse::<u64>()?;
        for p in records {
            if !p.validate() {
                bail!("peer sent invalid playback progress");
            }
            clock = clock.max(p.revision);
            let old: Option<String> = tx
                .query_row(
                    "SELECT value FROM records WHERE kind='progress' AND key=?1",
                    [&p.item_id],
                    |r| r.get(0),
                )
                .optional()?;
            let replace = match old {
                Some(s) => p.newer_than(&serde_json::from_str(&s)?),
                None => true,
            };
            if replace {
                tx.execute(
                    "INSERT OR REPLACE INTO records VALUES('progress',?1,?2)",
                    params![p.item_id, serde_json::to_string(p)?],
                )?;
            }
        }
        tx.execute(
            "INSERT OR REPLACE INTO records VALUES('meta','clock',?1)",
            [clock.to_string()],
        )?;
        tx.commit()?;
        Ok(())
    }

    pub fn next_revision(&self) -> Result<u64> {
        let mut c = self.0.lock().unwrap();
        let tx = c.transaction()?;
        let clock: String = tx
            .query_row(
                "SELECT value FROM records WHERE kind='meta' AND key='clock'",
                [],
                |r| r.get(0),
            )
            .optional()?
            .unwrap_or_else(|| "0".into());
        let rev = clock
            .parse::<u64>()?
            .checked_add(1)
            .ok_or_else(|| anyhow::anyhow!("revision exhausted"))?;
        tx.execute(
            "INSERT OR REPLACE INTO records VALUES('meta','clock',?1)",
            [rev.to_string()],
        )?;
        tx.commit()?;
        Ok(rev)
    }

    pub fn merge_overrides(&self, records: &[MediaOverride]) -> Result<()> {
        let mut c = self.0.lock().unwrap();
        let tx = c.transaction()?;
        let clock: String = tx
            .query_row(
                "SELECT value FROM records WHERE kind='meta' AND key='clock'",
                [],
                |r| r.get(0),
            )
            .optional()?
            .unwrap_or_else(|| "0".into());
        let mut clock = clock.parse::<u64>()?;
        for r in records {
            if !r.validate() {
                bail!("peer sent invalid media override");
            }
            clock = clock.max(r.revision);
            let old: Option<String> = tx
                .query_row(
                    "SELECT value FROM records WHERE kind='media_override' AND key=?1",
                    [&r.item_id],
                    |row| row.get(0),
                )
                .optional()?;
            let replace = match old {
                Some(s) => r.newer_than(&serde_json::from_str(&s)?),
                None => true,
            };
            if replace {
                tx.execute(
                    "INSERT OR REPLACE INTO records VALUES('media_override',?1,?2)",
                    params![r.item_id, serde_json::to_string(r)?],
                )?;
            }
        }
        tx.execute(
            "INSERT OR REPLACE INTO records VALUES('meta','clock',?1)",
            [clock.to_string()],
        )?;
        tx.commit()?;
        Ok(())
    }

    pub fn merge_shelves(&self, records: &[Shelf]) -> Result<()> {
        let mut c = self.0.lock().unwrap();
        let tx = c.transaction()?;
        let clock: String = tx
            .query_row(
                "SELECT value FROM records WHERE kind='meta' AND key='clock'",
                [],
                |r| r.get(0),
            )
            .optional()?
            .unwrap_or_else(|| "0".into());
        let mut clock = clock.parse::<u64>()?;
        for r in records {
            if !r.validate() {
                bail!("peer sent invalid shelf");
            }
            clock = clock.max(r.revision);
            let old: Option<String> = tx
                .query_row(
                    "SELECT value FROM records WHERE kind='shelf' AND key=?1",
                    [&r.id],
                    |row| row.get(0),
                )
                .optional()?;
            let replace = match old {
                Some(s) => r.newer_than(&serde_json::from_str(&s)?),
                None => true,
            };
            if replace {
                tx.execute(
                    "INSERT OR REPLACE INTO records VALUES('shelf',?1,?2)",
                    params![r.id, serde_json::to_string(r)?],
                )?;
            }
        }
        tx.execute(
            "INSERT OR REPLACE INTO records VALUES('meta','clock',?1)",
            [clock.to_string()],
        )?;
        tx.commit()?;
        Ok(())
    }

    pub fn merge_bookmarks(&self, records: &[Bookmark]) -> Result<()> {
        let mut c = self.0.lock().unwrap();
        let tx = c.transaction()?;
        let clock: String = tx
            .query_row(
                "SELECT value FROM records WHERE kind='meta' AND key='clock'",
                [],
                |r| r.get(0),
            )
            .optional()?
            .unwrap_or_else(|| "0".into());
        let mut clock = clock.parse::<u64>()?;
        for r in records {
            if !r.validate() {
                bail!("peer sent invalid bookmark");
            }
            clock = clock.max(r.revision);
            let old: Option<String> = tx
                .query_row(
                    "SELECT value FROM records WHERE kind='bookmark' AND key=?1",
                    [&r.id],
                    |row| row.get(0),
                )
                .optional()?;
            let replace = match old {
                Some(s) => r.newer_than(&serde_json::from_str(&s)?),
                None => true,
            };
            if replace {
                tx.execute(
                    "INSERT OR REPLACE INTO records VALUES('bookmark',?1,?2)",
                    params![r.id, serde_json::to_string(r)?],
                )?;
            }
        }
        tx.execute(
            "INSERT OR REPLACE INTO records VALUES('meta','clock',?1)",
            [clock.to_string()],
        )?;
        tx.commit()?;
        Ok(())
    }

    pub fn replace_search_index(&self, docs: &[SearchDoc]) -> Result<()> {
        let mut c = self.0.lock().unwrap();
        let tx = c.transaction()?;
        tx.execute("DELETE FROM search_fts", [])?;
        {
            let mut stmt = tx.prepare(
                "INSERT INTO search_fts(item_id, source_type, timestamp, title, body) VALUES(?1,?2,?3,?4,?5)",
            )?;
            for doc in docs {
                stmt.execute(params![
                    doc.item_id,
                    doc.source_type,
                    doc.timestamp,
                    doc.title,
                    doc.body
                ])?;
            }
        }
        tx.commit()?;
        Ok(())
    }

    pub fn query_search(&self, match_expr: &str, limit: usize) -> Result<Vec<FtsHit>> {
        let c = self.0.lock().unwrap();
        let mut stmt = c.prepare(
            "SELECT item_id, source_type, CAST(timestamp AS REAL), title,
                    snippet(search_fts, 4, '[', ']', '…', 18)
             FROM search_fts
             WHERE search_fts MATCH ?1
             ORDER BY bm25(search_fts, 2.0, 1.0)
             LIMIT ?2",
        )?;
        let rows = stmt.query_map(params![match_expr, limit as i64], |r| {
            Ok(FtsHit {
                item_id: r.get(0)?,
                source_type: r.get(1)?,
                timestamp: r.get(2)?,
                title: r.get(3)?,
                snippet: r.get(4)?,
            })
        })?;
        rows.collect::<std::result::Result<Vec<_>, _>>()
            .map_err(Into::into)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rewind_wins_after_sync_and_old_offline_updates_do_not() {
        let dir = tempfile::tempdir().unwrap();
        let a = Store::open(&dir.path().join("a.sqlite")).unwrap();
        let b = Store::open(&dir.path().join("b.sqlite")).unwrap();
        let id = "a".repeat(64);
        let first = a.progress(&id, "a", 300.0, None, false).unwrap();
        b.merge_progress(std::slice::from_ref(&first)).unwrap();
        let rewind = b.progress(&id, "b", 120.0, None, false).unwrap();
        a.merge_progress(&[rewind.clone(), first]).unwrap();
        assert_eq!(a.get::<Progress>("progress", &id).unwrap().unwrap(), rewind);
        assert!(a.progress(&id, "a", -1.0, None, false).is_err());
    }
    #[test]
    fn concurrent_edits_converge() {
        let dir = tempfile::tempdir().unwrap();
        let a = Store::open(&dir.path().join("a.sqlite")).unwrap();
        let b = Store::open(&dir.path().join("b.sqlite")).unwrap();
        let id = "b".repeat(64);
        let pa = a.progress(&id, "a", 200.0, None, false).unwrap();
        let pb = b.progress(&id, "b", 50.0, None, false).unwrap();
        a.merge_progress(std::slice::from_ref(&pb)).unwrap();
        b.merge_progress(&[pa]).unwrap();
        assert_eq!(
            a.all::<Progress>("progress").unwrap(),
            b.all::<Progress>("progress").unwrap()
        );
    }
}
