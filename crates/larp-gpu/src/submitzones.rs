//! The submit path's Tracy zones and optional CPU-stage timings:
//! the title's queue calls and
//! present, the frame event wait, the layer's places around a submission
//! ([`enter`]), the stages of a submission one after another inside it
//! ([`submission`], [`to`]), and the waits and host calls inside those
//! ([`within`], [`host`]).
//!
//! A place entered is a zone until its guard goes; a stage is a zone from
//! its [`to`] until the next one or the end of the place it is in. A place
//! entered inside a stage is a zone inside the stage's, its own stages end
//! with it, and the stage goes on after it: zones end in the order they
//! began.
//! A reader of the trace finds the frames by "the title's present".

use std::cell::RefCell;
use std::sync::OnceLock;
use std::time::{Duration, Instant};
use larp_tracy::Zone;

/// A place or stage that has a zone.
#[derive(Clone, Copy, Debug)]
pub(crate) enum Place {
    // `Host::submit`, stage by stage.
    /// Waiting for the submission lock.
    Lock,
    /// `plan_card_order`.
    Plan,
    /// `late_blocked` and the settle or wait it asks for.
    Blocked,
    /// The sweep, with the settle made for it.
    Sweep,
    /// `make_waiting`, `shadow::preparing`.
    Begin,
    /// The one write-watch asking, its rechecks and the settles they ask for.
    AskOnce,
    /// `run_deferred` of each list (with its planned fills' wait).
    Steps,
    /// `prelude` of each list.
    Preludes,
    /// `Batch::flush`.
    Flush,
    /// `ask_once_end`, `take_snapshots`, the settle for card results.
    Snapshots,
    PiecesSend,
    TextureSend,
    SmallSend,
    CardBefore,
    /// The host's `ExecuteCommandLists` of the lists, its `Signal`, the
    /// card clock's signal.
    Execute,
    /// After the send: the ranges the flight declares, until the return.
    After,
    /// A submission that is waited for: from its execute to the return.
    Sync,
    // Outside `Host::submit`.
    /// The title's `ExecuteCommandLists`, outside what is below.
    Queue,
    /// `execute_late` around its submission: joining the line of flights.
    Join,
    /// `execute_late` after the join: the settle or wait it asks for
    /// (fewer than 256 lists in the air; bottom-of-pipe writes).
    Most,
    /// `land`: landed flights' lists reset and kept.
    Land,
    /// `queue::release_held`, outside the submissions it makes.
    Release,
    /// The title's present, outside the above.
    Present,
    /// The title's queue `Signal`.
    Signal,
    /// The title's queue `Wait`.
    Wait,
    /// The frame event wait (`frame::wait`, sleeping to the tick).
    FrameWait,
}

/// A wait or host call inside a place ([`within`]).
#[derive(Clone, Copy)]
pub(crate) enum Kind {
    /// Waiting for flights to land, or for the card.
    Landings,
    /// Waiting for the submission lock outside a submission.
    Lock,
    /// A host call of the layer's own: list resets and closes,
    /// `ExecuteCommandLists`, `UpdateTileMappings`, signals.
    Host,
}

thread_local! {
    /// The zone of the stage this thread is in.
    static STAGE: RefCell<Option<Zone>> = const { RefCell::new(None) };
    static TIMINGS: RefCell<Option<Timings>> = const { RefCell::new(None) };
}

const STAGES: usize = Place::FrameWait as usize + 1;

struct Timings {
    place: Place,
    since: Instant,
    buckets: [Duration; STAGES],
    textures: [Duration; Texture::Count as usize],
    texture_calls: [usize; Texture::Count as usize],
}

/// Subphases of the texture preparation stage. The drain's read and detile
/// times are nested in EventsTake. Detile is nested in TitleRead.
#[derive(Clone, Copy)]
pub(crate) enum Texture {
    Mips,
    MipMaintenance,
    MipTake,
    MipBurst,
    MipList,
    MipResolve,
    MipOnceWait,
    MipEarly,
    MipCreate,
    MipRecord,
    MipClose,
    MipQueue,
    TexheapBudget,
    TexheapAllocate,
    MipPublish,
    MipDescriptors,
    EventsTake,
    EventsUpload,
    FlipAndRetire,
    ReaderWait,
    Create,
    UploadAlloc,
    TitleRead,
    Detile,
    Count,
}

pub(crate) fn texture<R>(phase: Texture, f: impl FnOnce() -> R) -> R {
    let _timing = texture_scope(phase);
    f()
}

pub(crate) struct TextureTiming(Texture, Instant);

pub(crate) fn texture_scope(phase: Texture) -> Option<TextureTiming> {
    (threshold().is_some() && TIMINGS.with_borrow(Option::is_some))
        .then(|| TextureTiming(phase, Instant::now()))
}

impl Drop for TextureTiming {
    fn drop(&mut self) {
        TIMINGS.with_borrow_mut(|current| {
            if let Some(current) = current {
                current.textures[self.0 as usize] += self.1.elapsed();
                current.texture_calls[self.0 as usize] += 1;
            }
        });
    }
}

fn threshold() -> Option<Duration> {
    static THRESHOLD: OnceLock<Option<Duration>> = OnceLock::new();
    *THRESHOLD.get_or_init(|| {
        std::env::var("LARP_ARC_PREP_TRACE_MS").ok()?.parse::<u64>().ok()
            .filter(|&n| n != 0).map(Duration::from_millis)
    })
}

impl Timings {
    fn charge(&mut self, now: Instant) {
        self.buckets[self.place as usize] += now.saturating_duration_since(self.since);
        self.since = now;
    }

    fn report(mut self) {
        self.charge(Instant::now());
        // Exclude the explicit execution, post-submission and GPU wait stages.
        let total: Duration = self.buckets[..Place::Execute as usize].iter().sum();
        if threshold().is_some_and(|minimum| total >= minimum) {
            let ms = |place: Place| self.buckets[place as usize].as_secs_f64() * 1e3;
            let tex = |phase: Texture| self.textures[phase as usize].as_secs_f64() * 1e3;
            tracing::warn!(
                total_ms = total.as_secs_f64() * 1e3,
                lock_ms = ms(Place::Lock), plan_ms = ms(Place::Plan),
                blocked_ms = ms(Place::Blocked), sweep_ms = ms(Place::Sweep),
                begin_ms = ms(Place::Begin), write_watch_ms = ms(Place::AskOnce),
                deferred_ms = ms(Place::Steps), prelude_ms = ms(Place::Preludes),
                flush_ms = ms(Place::Flush), snapshots_ms = ms(Place::Snapshots),
                pieces_ms = ms(Place::PiecesSend), texture_ms = ms(Place::TextureSend),
                small_uploads_ms = ms(Place::SmallSend), card_before_ms = ms(Place::CardBefore),
                mip_drain_ms = tex(Texture::Mips),
                mip_maintenance_ms = tex(Texture::MipMaintenance), mip_take_ms = tex(Texture::MipTake),
                mip_burst_ms = tex(Texture::MipBurst), mip_list_ms = tex(Texture::MipList),
                mip_resolve_ms = tex(Texture::MipResolve), mip_once_wait_ms = tex(Texture::MipOnceWait),
                mip_early_ms = tex(Texture::MipEarly),
                mip_create_ms = tex(Texture::MipCreate),
                mip_create_attempts = self.texture_calls[Texture::MipCreate as usize],
                texheap_budget_ms = tex(Texture::TexheapBudget), texheap_allocate_ms = tex(Texture::TexheapAllocate),
                mip_record_ms = tex(Texture::MipRecord), mip_close_ms = tex(Texture::MipClose),
                mip_queue_ms = tex(Texture::MipQueue), mip_publish_ms = tex(Texture::MipPublish),
                mip_descriptors_ms = tex(Texture::MipDescriptors), event_take_ms = tex(Texture::EventsTake),
                event_upload_ms = tex(Texture::EventsUpload), flip_retire_ms = tex(Texture::FlipAndRetire),
                reader_wait_ms = tex(Texture::ReaderWait), texture_create_ms = tex(Texture::Create),
                texture_upload_alloc_ms = tex(Texture::UploadAlloc),
                title_read_and_detile_ms = tex(Texture::TitleRead), detile_ms = tex(Texture::Detile),
                "Arc diagnostic: slow CPU submission stages"
            );
        }
    }
}

fn of(place: Place) -> Zone {
    use larp_tracy::location as at;
    if !larp_tracy::connected() {
        return Zone::off();
    }
    Zone::at(match place {
        Place::Lock => at!("submit: the submission lock"),
        Place::Plan => at!("submit: plan_card_order"),
        Place::Blocked => at!("submit: late_blocked"),
        Place::Sweep => at!("submit: sweep"),
        Place::Begin => at!("submit: make_waiting"),
        Place::AskOnce => at!("submit: the write-watch asking"),
        Place::Steps => at!("submit: steps (copies, refreshes, fills)"),
        Place::Preludes => at!("submit: preludes"),
        Place::Flush => at!("submit: flushes"),
        Place::Snapshots => at!("submit: snapshots"),
        Place::PiecesSend => at!("submit: pieces_send"),
        Place::TextureSend => at!("submit: texture_send"),
        Place::SmallSend => at!("submit: small_send"),
        Place::CardBefore => at!("submit: card_before"),
        Place::Execute => at!("submit: execute and signal"),
        Place::After => at!("submit: after the send"),
        Place::Sync => at!("submit: waited-for submission"),
        Place::Queue => at!("the title's ExecuteCommandLists"),
        Place::Join => at!("execute_late: join the line"),
        Place::Most => at!("execute_late: wait below the outstanding-list limit"),
        Place::Land => at!("land: lists reset"),
        Place::Release => at!("release_held"),
        Place::Present => at!("the title's present"),
        Place::Signal => at!("the title's queue Signal"),
        Place::Wait => at!("the title's queue Wait"),
        Place::FrameWait => at!("frame event wait"),
    })
}

/// A place's zone and the stage it interrupts, until the guard goes.
#[must_use]
pub(crate) struct Opened {
    zone: Option<Zone>,
    outer: Option<Zone>,
    timings: Option<Option<Timings>>,
}

/// In `place` until the guard goes.
pub(crate) fn enter(place: Place) -> Opened {
    if !larp_tracy::ON {
        return Opened { zone: None, outer: None, timings: None };
    }
    let zone = of(place);
    let outer = STAGE.with(|s| s.take());
    Opened { zone: Some(zone), outer, timings: None }
}

/// `Host::submit` until the guard goes: its first stage is the lock.
pub(crate) fn submission() -> Opened {
    let timings = threshold().map(|_| {
        TIMINGS.with(|t| t.replace(Some(Timings {
            place: Place::Lock,
            since: Instant::now(),
            buckets: [Duration::ZERO; STAGES],
            textures: [Duration::ZERO; Texture::Count as usize],
            texture_calls: [0; Texture::Count as usize],
        })))
    });
    if !larp_tracy::ON {
        return Opened { zone: None, outer: None, timings };
    }
    let zone = larp_tracy::zone!("submission");
    let outer = STAGE.with(|s| s.replace(Some(of(Place::Lock))));
    Opened { zone: Some(zone), outer, timings }
}

impl Drop for Opened {
    fn drop(&mut self) {
        if let Some(outer) = self.timings.take()
            && let Some(timings) = TIMINGS.with(|t| t.replace(outer))
        {
            timings.report();
        }
        if !larp_tracy::ON {
            return;
        }
        // Its last stage, then itself, then the stage it interrupted
        // goes on: zones end in the order they began.
        drop(STAGE.with(|s| s.take()));
        drop(self.zone.take());
        let outer = self.outer.take();
        STAGE.with(|s| *s.borrow_mut() = outer);
    }
}

/// The next stage of a submission (or the next part of a place).
pub(crate) fn to(place: Place) {
    if threshold().is_some() {
        TIMINGS.with_borrow_mut(|current| {
            if let Some(current) = current {
                current.charge(Instant::now());
                current.place = place;
            }
        });
    }
    if !larp_tracy::ON {
        return;
    }
    drop(STAGE.with(|s| s.take()));
    let next = of(place);
    STAGE.with(|s| *s.borrow_mut() = Some(next));
}

/// A wait or host call, a zone until it goes.
pub(crate) fn within(kind: Kind) -> Zone {
    use larp_tracy::location as at;
    if !larp_tracy::connected() {
        return Zone::off();
    }
    Zone::at(match kind {
        Kind::Landings => at!("wait: landings or the card"),
        Kind::Lock => at!("wait: the submission lock"),
        Kind::Host => at!("host call"),
    })
}

/// `f`, a host call of the layer's own ([`Kind::Host`]).
pub(crate) fn host<R>(f: impl FnOnce() -> R) -> R {
    let _host = within(Kind::Host);
    f()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn repeated_stage_charges_only_its_elapsed_intervals() {
        let start = Instant::now();
        let mut timings = Timings {
            place: Place::Steps, since: start, buckets: [Duration::ZERO; STAGES],
            textures: [Duration::ZERO; Texture::Count as usize],
            texture_calls: [0; Texture::Count as usize],
        };
        timings.charge(start + Duration::from_millis(100));
        timings.place = Place::Snapshots;
        timings.charge(start + Duration::from_millis(350));
        timings.place = Place::Steps;
        timings.charge(start + Duration::from_millis(950));
        assert_eq!(timings.buckets[Place::Steps as usize], Duration::from_millis(700));
        assert_eq!(timings.buckets[Place::Snapshots as usize], Duration::from_millis(250));
    }
}
