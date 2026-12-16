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
use std::sync::atomic::{AtomicUsize, Ordering};
use windows::Win32::Graphics::Direct3D12::*;

const RECORD_BYTES: usize = 12;
const SAMPLES_PER_SHADER: usize = 24;
static SAMPLES: [AtomicUsize; SHADERS.len()] = [const { AtomicUsize::new(0) }; SHADERS.len()];

pub(crate) fn indirect_readback() -> bool {
    static ENABLED: OnceLock<bool> = OnceLock::new();
    *ENABLED.get_or_init(|| {
        let on = enabled() && std::env::var("LARP_ARC_DIAG_INDIRECT_READBACK").as_deref() == Ok("1");
        if on {
            tracing::info!("Arc diagnostic: bounded GPU indirect argument readback enabled");
        }
        on
    })
}

pub(crate) fn indirect_checkpoints() -> bool {
    static ON: OnceLock<bool> = OnceLock::new();
    *ON.get_or_init(|| {
        let on = indirect_readback()
            && std::env::var("LARP_ARC_DIAG_INDIRECT_CHECKPOINT").as_deref() == Ok("1")
            && !crate::queues::async_compute();
        if on {
            tracing::info!("Arc diagnostic: fence checkpoint before world-load compute enabled");
        }
        on
    })
}

pub(crate) fn claim_indirect_checkpoint() -> bool {
    static CUTS: AtomicUsize = AtomicUsize::new(0);
    CUTS.fetch_update(Ordering::Relaxed, Ordering::Relaxed, |n| (n < 4).then_some(n + 1)).is_ok()
}

pub(crate) fn rejected_mesh(list: &crate::host::HostList, address: u64, reason: &str) {
    static REJECTIONS: AtomicUsize = AtomicUsize::new(0);
    if REJECTIONS.fetch_add(1, Ordering::Relaxed) < 16 {
        record(list.id(), format!("indirect mesh rejected address={address:#x} reason={reason}"));
        tracing::warn!(list_id = list.id(), address = format_args!("{address:#x}"), reason,
            "Arc diagnostic: indirect mesh recording rejected");
    }
}

/// A private staging record belonging to one open command list. It is
/// mapped only by the list's completed-submission path.
pub(crate) struct IndirectSnapshot {
    readback: ID3D12Resource,
    _source: ID3D12Resource,
    shader: String,
    list: u64,
    trace: u64,
    offset: u64,
    guest: Option<(u64, Option<[u32; 3]>)>,
}

fn record_words(bytes: [u8; RECORD_BYTES]) -> [u32; 3] {
    std::array::from_fn(|i| u32::from_le_bytes(bytes[i * 4..i * 4 + 4].try_into().unwrap()))
}

pub(crate) fn make_readback(device: &ID3D12Device) -> windows::core::Result<ID3D12Resource> {
    let heap = D3D12_HEAP_PROPERTIES { Type: D3D12_HEAP_TYPE_READBACK, ..Default::default() };
    let mut desc = crate::poolheap::buffer_desc(RECORD_BYTES as u64);
    desc.Flags = D3D12_RESOURCE_FLAG_NONE;
    let mut resource = None;
    // SAFETY: a private readback allocation, used solely for copy destinations.
    unsafe { device.CreateCommittedResource(&heap, D3D12_HEAP_FLAG_NONE, &desc,
        D3D12_RESOURCE_STATE_COPY_DEST, None, &mut resource)? };
    let buffer = resource.ok_or_else(windows::core::Error::empty)?;
    crate::hostmem::committed(crate::hostmem::Pool::Diagnostics, &heap, &buffer);
    Ok(buffer)
}

pub(crate) fn snapshot_indirect(
    list: &crate::host::HostList, trace: u64, shader: &str, source: &ID3D12Resource, offset: u64,
    guest_address: Option<u64>,
) {
    if !indirect_readback() {
        return;
    }
    let Some(index) = SHADERS.iter().position(|&candidate| candidate == shader) else { return };
    // SAFETY: the command holds the selected argument resource.
    let desc = unsafe { source.GetDesc() };
    if desc.Dimension != D3D12_RESOURCE_DIMENSION_BUFFER || !offset.is_multiple_of(4)
        || offset.checked_add(RECORD_BYTES as u64).is_none_or(|end| end > desc.Width)
        || SAMPLES[index].fetch_update(Ordering::Relaxed, Ordering::Relaxed,
            |n| (n < SAMPLES_PER_SHADER).then_some(n + 1)).is_err()
    {
        return;
    }
    let Some(host) = crate::host::host() else { return };
    let readback = match make_readback(&host.device) {
        Ok(buffer) => buffer,
        Err(error) => {
            tracing::warn!(%error, trace, "Arc diagnostic: cannot allocate indirect readback");
            return;
        }
    };
    let guest = guest_address.map(|address| {
        let mut bytes = [0; RECORD_BYTES];
        let value = crate::host::read_title(address as *const u8, &mut bytes).then(|| record_words(bytes));
        (address, value)
    });
    #[cfg(feature = "diagnostics")]
    list.note_op(|| format!("Arc indirect GPU snapshot trace={trace}"));
    #[cfg(not(feature = "diagnostics"))]
    list.note_program(|| format!("Arc indirect GPU snapshot trace={trace}"));
    list.note_gpu_work();
    // SAFETY: open list, checked source bounds, and a private readback buffer.
    unsafe { copy_indirect_record(&list.list7, source, offset, &readback) };
    list.defer_arc_indirect(IndirectSnapshot {
        readback, _source: source.clone(), shader: shader.to_owned(), list: list.id(), trace, offset, guest,
    });
}

/// The source range and destination must be live, inside their buffers,
/// and synchronized with any producers on other queues.
pub(crate) unsafe fn copy_indirect_record(
    list: &ID3D12GraphicsCommandList7, source: &ID3D12Resource, offset: u64, readback: &ID3D12Resource,
) {
    crate::barriers::indirect_snapshot_barrier(list, source, true);
    unsafe { list.CopyBufferRegion(readback, 0, source, offset, RECORD_BYTES as u64) };
    crate::barriers::indirect_snapshot_barrier(list, source, false);
}

pub(crate) fn mapped_record(readback: &ID3D12Resource) -> windows::core::Result<[u32; 3]> {
    let mut data = std::ptr::null_mut();
    let range = D3D12_RANGE { Begin: 0, End: RECORD_BYTES };
    // SAFETY: called after the copy's fence was confirmed. The buffer
    // has exactly one record and is never written through this mapping.
    unsafe {
        readback.Map(0, Some(&range), Some(&mut data))?;
        let words = record_words(data.cast::<[u8; RECORD_BYTES]>().read_unaligned());
        readback.Unmap(0, Some(&D3D12_RANGE::default()));
        Ok(words)
    }
}

impl IndirectSnapshot {
    pub(crate) fn land(self) {
        match mapped_record(&self.readback) {
            Ok(groups) => tracing::info!(list_id = self.list, trace = self.trace, shader = %self.shader,
                offset = self.offset, ?groups, guest_at_recording = ?self.guest,
                "Arc diagnostic: completed GPU indirect argument snapshot"),
            Err(error) => tracing::warn!(%error, trace = self.trace, "Arc diagnostic: cannot map completed indirect snapshot"),
        }
    }
}
