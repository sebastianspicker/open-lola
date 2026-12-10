//! Multi-SID session profiles and sequential/concurrent software session runners.

use crate::config::{DEFAULT_AUDIO_PORT, DEFAULT_CONTROL_PORT, DEFAULT_VIDEO_PORT};
use crate::station::profile::{profile_to_settings, SessionProfile};
use crate::station::session::{run_session, SessionOptions, SessionResult};
use crate::station::sync::lock_unpoison;
use serde_json::{json, Value};
use std::collections::BTreeSet;
use std::sync::{Arc, Mutex};
use std::thread;

/// Build one SessionProfile per SID.
pub fn create_sid_profiles(
    session_ids: &[i64],
    remote_ip: &str,
    local_ip: &str,
    camera_mode_id: &str,
) -> Result<Vec<SessionProfile>, String> {
    if session_ids.is_empty() {
        return Err("session_ids must contain at least one SID".into());
    }
    let mut seen = std::collections::BTreeSet::new();
    for &sid in session_ids {
        if !seen.insert(sid) {
            return Err(format!("session_ids must be unique, got {session_ids:?}"));
        }
    }
    let mut profiles = Vec::new();
    for &sid in session_ids {
        let p = SessionProfile {
            remote_ip: remote_ip.into(),
            local_ip: local_ip.into(),
            control_port: DEFAULT_CONTROL_PORT,
            audio_port: DEFAULT_AUDIO_PORT,
            video_port: DEFAULT_VIDEO_PORT,
            session_id: sid,
            camera_mode_id: camera_mode_id.into(),
            ..SessionProfile::default()
        };
        profiles.push(p);
    }
    Ok(profiles)
}

#[derive(Debug, Clone, Default)]
pub struct MultiSidRunResult {
    pub session_ids: Vec<i64>,
    pub results: Vec<SessionResult>,
    pub ok: bool,
    pub error: String,
}

impl MultiSidRunResult {
    pub fn to_json(&self) -> Value {
        json!({
            "ok": self.ok,
            "error": self.error,
            "session_ids": self.session_ids,
            "results": self.results.iter().map(|r| r.to_json()).collect::<Vec<_>>(),
        })
    }
}

/// Run run_session once per profile, in order.
pub fn run_sequential_sessions(
    profiles: &[SessionProfile],
    timeout: f64,
    options: Option<SessionOptions>,
) -> Result<MultiSidRunResult, String> {
    if profiles.is_empty() {
        return Err("profiles must contain at least one SessionProfile".into());
    }
    let mut aggregate = MultiSidRunResult::default();
    let mut opts = options.unwrap_or_else(|| {
        let mut o = SessionOptions::demo();
        o.control_extras = false;
        o.use_catalog_geometry = false;
        o
    });
    opts.serialize_loopback = true;

    let mut all_ok = true;
    for profile in profiles {
        let settings = profile_to_settings(profile);
        let result = run_session(settings, timeout, opts.clone());
        aggregate.session_ids.push(profile.session_id);
        if !result.ok {
            all_ok = false;
            aggregate.error = format!(
                "SID {} failed: {}",
                profile.session_id,
                if result.error.is_empty() {
                    "unknown"
                } else {
                    &result.error
                }
            );
        }
        aggregate.results.push(result);
    }
    aggregate.ok = all_ok;
    Ok(aggregate)
}

/// Run up to 3 concurrent sessions (closed 2.0 style).
pub fn run_concurrent_sessions(
    profiles: &[SessionProfile],
    timeout: f64,
    options: Option<SessionOptions>,
) -> Result<MultiSidRunResult, String> {
    if profiles.is_empty() {
        return Err("profiles must contain at least one SessionProfile".into());
    }
    if profiles.len() > 3 {
        return Err("max 3 concurrent SIDs".into());
    }
    let base_opts = options.unwrap_or_else(|| {
        let mut o = SessionOptions::demo();
        o.control_extras = false;
        o.use_catalog_geometry = false;
        o
    });
    validate_concurrent_bindings(profiles, &base_opts)?;

    let results: Arc<Mutex<Vec<(usize, i64, SessionResult)>>> = Arc::new(Mutex::new(Vec::new()));
    let mut handles = Vec::new();

    for (idx, profile) in profiles.iter().enumerate() {
        let settings = profile_to_settings(profile);
        let sid = profile.session_id;
        let mut opts = base_opts.clone();
        // Allow true concurrency: each session uses ephemeral peer ports
        opts.serialize_loopback = false;
        let results = results.clone();
        handles.push((
            sid,
            thread::spawn(move || {
                let result = run_session(settings, timeout, opts);
                lock_unpoison(&results).push((idx, sid, result));
            }),
        ));
    }
    let mut panicked_sid = None;
    for (sid, h) in handles {
        if h.join().is_err() {
            panicked_sid.get_or_insert(sid);
        }
    }

    let mut pairs = lock_unpoison(&results).clone();
    pairs.sort_by_key(|(idx, _, _)| *idx);

    let mut aggregate = MultiSidRunResult::default();
    let mut all_ok = true;
    for (_, sid, result) in pairs {
        aggregate.session_ids.push(sid);
        if !result.ok {
            all_ok = false;
            if aggregate.error.is_empty() {
                aggregate.error = format!(
                    "SID {sid} failed: {}",
                    if result.error.is_empty() {
                        "unknown"
                    } else {
                        &result.error
                    }
                );
            }
        }
        aggregate.results.push(result);
    }
    if let Some(sid) = panicked_sid {
        all_ok = false;
        aggregate.error = format!("SID {sid} session thread panicked");
    } else if aggregate.results.len() != profiles.len() {
        all_ok = false;
        aggregate.error = "fewer session results than profiles".into();
    }
    aggregate.ok = all_ok;
    Ok(aggregate)
}

fn validate_concurrent_bindings(
    profiles: &[SessionProfile],
    options: &SessionOptions,
) -> Result<(), String> {
    if options.is_loopback() {
        return Ok(());
    }
    let mut bindings = BTreeSet::new();
    for profile in profiles {
        let binding = (
            profile.bind_ip.clone(),
            profile.control_port,
            profile.audio_port,
            profile.video_port,
        );
        if !bindings.insert(binding.clone()) {
            return Err(format!(
                "concurrent SID profiles collide on {} control={} audio={} video={}; assign a distinct local bind address or port tuple",
                binding.0, binding.1, binding.2, binding.3
            ));
        }
    }
    Ok(())
}

/// CLI helper: parse "1,2" SIDs and run sequential or concurrent.
pub fn run_multi_sid(
    sids: &[i64],
    remote: &str,
    timeout: f64,
    frames: u32,
    concurrent: bool,
) -> Result<MultiSidRunResult, String> {
    let profiles = create_sid_profiles(sids, remote, "127.0.0.1", "009")?;
    let mut opts = SessionOptions::demo();
    opts.stream_frames = frames.max(1);
    opts.control_extras = false;
    opts.use_catalog_geometry = true;
    if concurrent {
        run_concurrent_sessions(&profiles, timeout, Some(opts))
    } else {
        run_sequential_sessions(&profiles, timeout, Some(opts))
    }
}
