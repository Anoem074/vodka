//! Bounded host-side recording for the recurring Arc compute sequence.
//! No GPU readback or additional GPU work in trace-only runs.

use std::collections::VecDeque;
use std::sync::{Mutex, OnceLock};

const SHADERS: [&str; 5] = [
    "6d7fe7745ab9c6d8", "3592426e3e9142d8", "741447eb077ae6d3",
    "f22a76fcb967ee59", "117143a278e9a631",
];
const CAPACITY: usize = 96;

struct Entry {
    list: Option<u64>,
    text: String,
}

#[derive(Default)]
struct Trace {
    sequence: u64,
    entries: VecDeque<Entry>,
    zero_uavs: VecDeque<Entry>,
}

static TRACE: Mutex<Option<Trace>> = Mutex::new(None);

pub(crate) fn enabled() -> bool {
    static ENABLED: OnceLock<bool> = OnceLock::new();
    *ENABLED.get_or_init(|| {
        let enabled = std::env::var("LARP_ARC_CRASH_TRACE").as_deref() == Ok("1");
        if enabled {
            tracing::info!("Arc diagnostic: bounded world-load compute recording enabled");
        }
        enabled
    })
}

pub(crate) fn selected(shader: &str) -> bool {
    enabled() && SHADERS.contains(&shader)
}

pub(crate) fn extra_barrier() -> bool {
    static ENABLED: OnceLock<bool> = OnceLock::new();
    *ENABLED.get_or_init(|| {
        let enabled = std::env::var("LARP_ARC_DIAG_COMPUTE_BARRIER").as_deref() == Ok("1");
        if enabled {
            tracing::info!("Arc diagnostic: extra ordering before the traced compute sequence");
        }
        enabled
    })
}

fn bounded(entries: &mut VecDeque<Entry>, entry: Entry, limit: usize) {
    if entries.len() == limit {
        entries.pop_front();
    }
    entries.push_back(entry);
}

pub(crate) fn record(list: u64, text: String) -> u64 {
    let mut trace = TRACE.lock().unwrap_or_else(|e| e.into_inner());
    let trace = trace.get_or_insert_with(Trace::default);
    trace.sequence += 1;
    let text = format!("trace={} list_id={list} {text}", trace.sequence);
    bounded(&mut trace.entries, Entry { list: Some(list), text }, CAPACITY);
    trace.sequence
}

pub(crate) fn zero_uav(text: String) {
    let mut trace = TRACE.lock().unwrap_or_else(|e| e.into_inner());
    let trace = trace.get_or_insert_with(Trace::default);
    let text = format!("zero UAV after trace={} {text}", trace.sequence);
    bounded(&mut trace.zero_uavs, Entry { list: None, text }, 16);
}

pub(crate) fn dump(runs: &[&crate::host::HostList]) {
    if !enabled() {
        return;
    }
    // Avoid holding the lock through logging. The process is leaving this device.
    let trace = TRACE.lock().unwrap_or_else(|e| e.into_inner()).take();
    let Some(trace) = trace else { return };
    for entry in trace.zero_uavs {
        tracing::error!("{}", entry.text);
    }
    for entry in trace.entries {
        if runs.is_empty() || runs.iter().any(|list| Some(list.id()) == entry.list) {
            // Separate lines keep this usable even when the main DRED report is truncated.
            for line in entry.text.lines() {
                tracing::error!("{}", line);
            }
        }
    }
}

pub(crate) fn list_limit() -> usize {
    static LIMIT: OnceLock<usize> = OnceLock::new();
    *LIMIT.get_or_init(|| {
        let value = std::env::var("LARP_ARC_DIAG_LIST_LIMIT").ok();
        let limit = value.as_deref().and_then(|s| s.parse().ok()).filter(|n| (1..=256).contains(n));
        if let Some(limit) = limit {
            tracing::info!(limit, "Arc diagnostic: outstanding host list limit");
            limit
        } else {
            if let Some(value) = value {
                tracing::warn!(value, "Arc diagnostic: invalid outstanding list limit (expected 1..=256)");
            }
            256
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn recorder_keeps_only_the_latest_entries() {
        let mut entries = VecDeque::new();
        for id in 0..5 {
            bounded(&mut entries, Entry { list: Some(id), text: id.to_string() }, 3);
        }
        assert_eq!(entries.iter().map(|entry| entry.list).collect::<Vec<_>>(), [Some(2), Some(3), Some(4)]);
    }
}
