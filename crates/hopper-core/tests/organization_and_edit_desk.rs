use hopper_core::{
    Config, Node,
    curation::{BookmarkInput, FillQueueInput, OverrideInput, ShelfInput},
    podcast::{Command, CutOptions, edit_desk::RerenderInput},
    search::SearchQuery,
};
use serde_json::Value;
use std::time::Duration;

fn wav(seconds: u32) -> Vec<u8> {
    let length = 8000 * seconds * 2;
    let mut bytes = Vec::new();
    bytes.extend_from_slice(b"RIFF");
    bytes.extend_from_slice(&(36 + length).to_le_bytes());
    bytes.extend_from_slice(b"WAVEfmt ");
    bytes.extend_from_slice(&16u32.to_le_bytes());
    bytes.extend_from_slice(&1u16.to_le_bytes());
    bytes.extend_from_slice(&1u16.to_le_bytes());
    bytes.extend_from_slice(&8000u32.to_le_bytes());
    bytes.extend_from_slice(&16000u32.to_le_bytes());
    bytes.extend_from_slice(&2u16.to_le_bytes());
    bytes.extend_from_slice(&16u16.to_le_bytes());
    bytes.extend_from_slice(b"data");
    bytes.extend_from_slice(&length.to_le_bytes());
    for i in 0..8000 * seconds {
        let sample = ((i as f32 * std::f32::consts::TAU * 220.0 / 8000.0).sin() * 1000.0) as i16;
        bytes.extend_from_slice(&sample.to_le_bytes());
    }
    bytes
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn curation_artwork_sync_fts5_spoiler_guard_and_fill_queue() {
    if std::process::Command::new("ffmpeg")
        .arg("-version")
        .output()
        .is_err()
    {
        eprintln!("SKIP: FFmpeg required for embedded artwork test");
        return;
    }

    let root = tempfile::tempdir().unwrap();
    let media_dir = root.path().join("media-src");
    std::fs::create_dir(&media_dir).unwrap();

    // Generate a 12-minute synthetic MP3 with embedded JPEG cover art.
    let wav_path = root.path().join("raw.wav");
    std::fs::write(&wav_path, wav(600)).unwrap();
    let img_path = root.path().join("cover.jpg");
    let status = std::process::Command::new("ffmpeg")
        .args([
            "-v",
            "quiet",
            "-y",
            "-f",
            "lavfi",
            "-i",
            "color=c=0x315843:s=128x128:d=1",
            "-frames:v",
            "1",
        ])
        .arg(&img_path)
        .status()
        .unwrap();
    assert!(status.success());

    let m4a_path = media_dir.join("chapter1.m4a");
    let status = std::process::Command::new("ffmpeg")
        .args(["-v", "quiet", "-y", "-i"])
        .arg(&wav_path)
        .args(["-i"])
        .arg(&img_path)
        .args([
            "-map",
            "0:a",
            "-map",
            "1:v",
            "-c:a",
            "aac",
            "-b:a",
            "32k",
            "-c:v",
            "mjpeg",
            "-disposition:v",
            "attached_pic",
            "-metadata",
            "title=Opening Act",
            "-metadata",
            "artist=Ada Lovelace",
        ])
        .arg(&m4a_path)
        .status()
        .unwrap();
    assert!(status.success());
    let original_bytes = std::fs::read(&m4a_path).unwrap();

    // Also add a second short file for fill-queue testing, plus dotfiles and a hidden directory that must be ignored.
    let short_path = media_dir.join("interlude.wav");
    std::fs::write(&short_path, wav(300)).unwrap();
    std::fs::write(media_dir.join("._chapter1.m4a"), wav(5)).unwrap();
    std::fs::write(media_dir.join(".hidden.wav"), wav(5)).unwrap();
    let hidden_dir = media_dir.join(".Trash");
    std::fs::create_dir(&hidden_dir).unwrap();
    std::fs::write(hidden_dir.join("deleted.wav"), wav(5)).unwrap();

    let (desktop_a, hello_a) = Node::start(Config {
        data_dir: root.path().join("desktop-a"),
        name: "Studio A".into(),
        local_only: true,
    })
    .await
    .unwrap();
    let (desktop_b, hello_b) = Node::start(Config {
        data_dir: root.path().join("desktop-b"),
        name: "Laptop B".into(),
        local_only: true,
    })
    .await
    .unwrap();

    let report = desktop_a.import(vec![media_dir.clone()]).await.unwrap();
    assert_eq!(
        report.added, 2,
        "dotfiles and hidden folders must be ignored"
    );

    // Shared folder scans must also ignore dotfiles and hidden folders, and populate file_created_at.
    let shared_info = desktop_a.share_folder(media_dir.clone()).await.unwrap();
    assert_eq!(shared_info.files, 2);

    let lib_a = desktop_a.library().unwrap();
    assert!(
        lib_a
            .items
            .iter()
            .all(|i| !i.media.filename.starts_with('.') && i.media.file_created_at > 0),
        "visible items must exclude dotfiles and expose file_created_at"
    );
    let mp3_item = lib_a
        .items
        .iter()
        .find(|i| i.media.filename == "chapter1.m4a")
        .unwrap()
        .clone();
    assert!(
        mp3_item.media.has_artwork,
        "ffprobe should detect embedded artwork"
    );

    // HTTP artwork endpoint requires valid token and serves real JPEG bytes.
    let http = reqwest::Client::new();
    let bad = http
        .get(format!(
            "http://127.0.0.1:{}/artwork/{}?grant=wrong",
            hello_a.port, mp3_item.media.id
        ))
        .send()
        .await
        .unwrap();
    assert_eq!(bad.status(), 401);

    let good = http
        .get(format!(
            "http://127.0.0.1:{}/artwork/{}?grant={}",
            hello_a.port, mp3_item.media.id, lib_a.artwork_token
        ))
        .send()
        .await
        .unwrap();
    assert_eq!(good.status(), 200);
    let art_bytes = good.bytes().await.unwrap();
    assert!(art_bytes.starts_with(&[0xFF, 0xD8]), "expected JPEG bytes");

    // Non-destructive metadata overlay reclassifies MP3 as audiobook with series & tags.
    desktop_a
        .set_media_override(
            &mp3_item.media.id,
            OverrideInput {
                title: Some("The Analytical Engine".into()),
                creator: Some("Ada Lovelace".into()),
                album: Some("Foundations".into()),
                series: Some("Computing Classics".into()),
                kind: Some("audiobook".into()),
                tags: vec!["history".into(), "favorites".into()],
                archived: false,
            },
        )
        .unwrap();

    // Original source file bytes must be 100% untouched.
    assert_eq!(std::fs::read(&m4a_path).unwrap(), original_bytes);

    // Create a shelf and a timestamped bookmark.
    let shelf = desktop_a
        .save_shelf(ShelfInput {
            id: None,
            name: "Weekend Walks".into(),
            description: "Great stories on foot".into(),
            item_ids: vec![mp3_item.media.id.clone()],
        })
        .unwrap();
    let bm = desktop_a
        .add_bookmark(BookmarkInput {
            item_id: mp3_item.media.id.clone(),
            position: 120.0,
            note: "Brilliant metaphor about weaving algebraic patterns".into(),
            quote: "The Engine weaves algebraic patterns".into(),
        })
        .unwrap();

    // Pair desktop_b with desktop_a and verify overrides, shelves, bookmarks, and artwork sync!
    let invite = desktop_a.invite().await.unwrap();
    desktop_b.pair(&invite).await.unwrap();
    let lib_b = desktop_b.library().unwrap();
    let synced_mp3 = lib_b
        .items
        .iter()
        .find(|i| i.media.id == mp3_item.media.id)
        .unwrap();
    assert_eq!(synced_mp3.media.title, "The Analytical Engine");
    assert_eq!(synced_mp3.media.kind, "audiobook");
    assert_eq!(synced_mp3.series, "Computing Classics");
    assert_eq!(synced_mp3.tags, vec!["history", "favorites"]);
    assert_eq!(synced_mp3.bookmark_count, 1);
    assert!(lib_b.shelves.iter().any(|s| s.id == shelf.id));
    assert!(lib_b.bookmarks.iter().any(|b| b.id == bm.id));

    // Paired peer fetches embedded artwork over Iroh!
    let peer_art = http
        .get(format!(
            "http://127.0.0.1:{}/artwork/{}?grant={}",
            hello_b.port, mp3_item.media.id, lib_b.artwork_token
        ))
        .send()
        .await
        .unwrap();
    assert_eq!(peer_art.status(), 200);
    assert!(peer_art.bytes().await.unwrap().starts_with(&[0xFF, 0xD8]));

    // FTS5 search finds bookmark quote & metadata tags.
    let hit = desktop_b
        .search(SearchQuery {
            query: "algebraic".into(),
            spoiler_safe: false,
            kind: None,
            shelf_id: None,
            limit: Some(10),
        })
        .unwrap();
    assert!(
        hit.hits
            .iter()
            .any(|h| h.source_type == "bookmark" && h.item_id == mp3_item.media.id)
    );

    // Fill-my-time queue builder packs items to fit a 20-minute window.
    let filled = desktop_a
        .fill_queue(FillQueueInput {
            minutes: 20,
            kind: None,
            shelf_id: None,
            unplayed_only: true,
            include_podcasts: true,
        })
        .unwrap();
    assert_eq!(filled.item_ids.len(), 2);
    assert!(filled.total_seconds >= 800.0 && filled.total_seconds <= 1200.0);

    // SSE endpoint rejects bad grant and streams live change notifications on valid grant.
    let bad_sse = http
        .get(format!(
            "http://127.0.0.1:{}/events?grant=nope",
            hello_a.port
        ))
        .send()
        .await
        .unwrap();
    assert_eq!(bad_sse.status(), 401);

    let sse_url = format!(
        "http://127.0.0.1:{}/events?grant={}",
        hello_a.port, lib_a.events_token
    );
    let mut sse_res = http.get(sse_url).send().await.unwrap();
    assert_eq!(sse_res.status(), 200);
    desktop_a.delete_bookmark(&bm.id).unwrap();
    let chunk = tokio::time::timeout(Duration::from_secs(3), sse_res.chunk())
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    let text = String::from_utf8_lossy(&chunk);
    assert!(
        text.contains("event: change"),
        "unexpected SSE frame: {text}"
    );

    desktop_a.close().await;
    desktop_b.close().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn edit_desk_rerender_transcripts_spoiler_guard_and_cleaned_rss() {
    if std::process::Command::new("ffmpeg")
        .arg("-version")
        .output()
        .is_err()
    {
        eprintln!("SKIP: FFmpeg required for edit desk test");
        return;
    }
    let python = if std::process::Command::new("python3")
        .arg("--version")
        .output()
        .is_ok()
    {
        "python3"
    } else {
        "python"
    };

    let root = tempfile::tempdir().unwrap();
    let desktop_dir = root.path().join("owner");
    std::fs::create_dir(&desktop_dir).unwrap();

    // Fixture agent returns TWO ad segments (2–4s and 8–10s) and increments a counter file so we can prove re-render does NOT re-invoke the agent!
    let count_file = root.path().join("agent_calls.txt");
    let script = root.path().join("agent.py");
    std::fs::write(
        &script,
        format!(
            r#"import argparse, json
p = argparse.ArgumentParser()
p.add_argument('--request')
p.add_argument('--output')
a = p.parse_args()
r = json.load(open(a.request))
with open({count_path:?}, 'a') as f:
    f.write('1\n')
json.dump({{
  'source_hash': r['source_hash'],
  'duration': r['duration'],
  'segments': [
    {{'start': 2.0, 'end': 4.0, 'kind': 'ad', 'confidence': 0.99, 'reason': 'First sponsor break'}},
    {{'start': 8.0, 'end': 10.0, 'kind': 'ad', 'confidence': 0.95, 'reason': 'Second sponsor break'}}
  ]
}}, open(a.output, 'w'))
"#,
            count_path = count_file.to_string_lossy()
        ),
    )
    .unwrap();
    std::fs::write(
        desktop_dir.join("agent-command.json"),
        serde_json::to_vec(&vec![
            python.to_string(),
            script.to_string_lossy().into_owned(),
        ])
        .unwrap(),
    )
    .unwrap();

    // Local feed server with a 14-second WAV episode and a WebVTT transcript.
    let audio = wav(14);
    let vtt = "WEBVTT\n\n00:00:00.000 --> 00:00:01.900\nWelcome to the early opening.\n\n00:00:05.000 --> 00:00:07.500\nMiddle chapter discussion.\n\n00:00:11.000 --> 00:00:13.500\nSecret twist ending revealed!\n";
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let feed_port = listener.local_addr().unwrap().port();
    let rss = format!(
        r#"<?xml version="1.0"?><rss version="2.0" xmlns:podcast="https://podcastindex.org/namespace/1.0"><channel><title>Edit Desk Show</title><description>Testing edit desk</description><item><title>Episode One</title><guid>ep-1</guid><pubDate>Thu, 12 Nov 2026 10:00:00 +0000</pubDate><enclosure url="http://127.0.0.1:{feed_port}/ep.wav" type="audio/wav"/><podcast:transcript url="http://127.0.0.1:{feed_port}/ep.vtt" type="text/vtt"/></item></channel></rss>"#
    );
    let feed_app = axum::Router::new()
        .route("/rss", axum::routing::get(move || async move { rss }))
        .route(
            "/ep.wav",
            axum::routing::get(move || async move {
                ([(axum::http::header::CONTENT_TYPE, "audio/wav")], audio)
            }),
        )
        .route(
            "/ep.vtt",
            axum::routing::get(move || async move {
                ([(axum::http::header::CONTENT_TYPE, "text/vtt")], vtt)
            }),
        );
    tokio::spawn(async move { axum::serve(listener, feed_app).await.unwrap() });

    let (node, hello) = Node::start(Config {
        data_dir: desktop_dir,
        name: "Owner".into(),
        local_only: true,
    })
    .await
    .unwrap();

    let sub = node
        .podcast_command(
            &hello.device.id,
            Command::Subscribe {
                url: format!("http://127.0.0.1:{feed_port}/rss"),
            },
        )
        .await
        .unwrap();
    let show_id = sub.show_id.unwrap();
    let ep_id = node.library().unwrap().podcasts.episodes[0].id.clone();

    let cut = node
        .podcast_command(
            &hello.device.id,
            Command::CutEpisode {
                episode_id: ep_id,
                options: CutOptions::default(),
            },
        )
        .await
        .unwrap();
    let job_id = cut.job_ids[0].clone();

    // Wait for initial cut job to finish.
    let mut ready = false;
    for _ in 0..100 {
        if node
            .library()
            .unwrap()
            .podcasts
            .jobs
            .iter()
            .any(|j| j.id == job_id && j.state == "ready")
        {
            ready = true;
            break;
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    assert!(ready, "initial cut job did not finish");
    assert_eq!(
        std::fs::read_to_string(&count_file)
            .unwrap()
            .lines()
            .count(),
        1
    );

    // Inspect via Edit Desk: both segments active, ~4 seconds removed from 14s.
    let analysis = node.job_analysis(&job_id).unwrap();
    assert_eq!(analysis.segments.len(), 2);
    assert!(analysis.segments.iter().all(|s| s.active_cut));
    assert!((analysis.removed_seconds - 4.0).abs() < 0.25);

    // Restore segment #1 (the 8–10s cut) locally without calling the agent again!
    let updated = node
        .rerender_job(
            &job_id,
            RerenderInput {
                excluded_segments: vec![1],
                fade_ms: Some(20),
                keep_promos: Some(true),
            },
        )
        .await
        .unwrap();
    assert_eq!(
        std::fs::read_to_string(&count_file)
            .unwrap()
            .lines()
            .count(),
        1,
        "Edit desk rerender must reuse cached analysis without calling agent again"
    );
    assert!(!updated.segments[1].active_cut);
    assert!(updated.segments[1].excluded);
    assert!((updated.removed_seconds - 2.0).abs() < 0.25);
    let cleaned_id = updated.output_id.clone().unwrap();

    // Transcript endpoint returns remapped cues for the cleaned item.
    let cues = node.transcript_for_item(&cleaned_id).unwrap();
    assert_eq!(cues.len(), 3);
    assert!(cues[2].text.contains("Secret twist ending"));
    // After removing only 2–4s (2s total), 11.0s maps to 9.0s!
    assert!((cues[2].start - 9.0).abs() < 0.25);

    // Spoiler-safe FTS5 search hides the "Secret twist" cue at 9s when playback position is 1s!
    node.set_progress(&cleaned_id, 1.0, Some(12.0), false)
        .unwrap();
    let safe = node
        .search(SearchQuery {
            query: "twist".into(),
            spoiler_safe: true,
            kind: None,
            shelf_id: None,
            limit: Some(10),
        })
        .unwrap();
    assert!(safe.hits.is_empty());
    assert_eq!(safe.spoiler_filtered, 1);

    // Once listening advances past 9s, spoiler-safe search reveals the transcript hit!
    node.set_progress(&cleaned_id, 10.0, Some(12.0), false)
        .unwrap();
    let unlocked = node
        .search(SearchQuery {
            query: "twist".into(),
            spoiler_safe: true,
            kind: None,
            shelf_id: None,
            limit: Some(10),
        })
        .unwrap();
    assert_eq!(unlocked.hits.len(), 1);
    assert_eq!(unlocked.hits[0].source_type, "transcript");
    assert_eq!(unlocked.spoiler_filtered, 0);

    // Private cleaned RSS feed requires feed_token and serves valid XML with cleaned enclosure.
    let lib = node.library().unwrap();
    let http = reqwest::Client::new();
    let rss_resp = http
        .get(format!(
            "http://127.0.0.1:{}/feeds/{}.xml?grant={}",
            hello.port, show_id, lib.feed_token
        ))
        .send()
        .await
        .unwrap();
    assert_eq!(rss_resp.status(), 200);
    let xml = rss_resp.text().await.unwrap();
    assert!(xml.contains("<rss version=\"2.0\""));
    assert!(xml.contains("Episode One (Cleaned)"));
    assert!(xml.contains(&format!("/media/{cleaned_id}?grant=")));

    // Verify JSON endpoint for job analysis works over HTTP too.
    let json_resp: Value = http
        .get(format!(
            "http://127.0.0.1:{}/api/podcasts/jobs/{}/analysis",
            hello.port, job_id
        ))
        .header("Authorization", format!("Bearer {}", hello.token))
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    assert_eq!(json_resp["segments"].as_array().unwrap().len(), 2);

    node.close().await;
}
