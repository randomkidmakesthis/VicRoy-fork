//! Command allocators that host lists share (`VICTORY_SHARED_ALLOCATORS=<n>`:
//! up to n lists record into one, 16 by default; `0`: each list has its own,
//! as before).
//!
//! Why: the driver's command memory is the allocator's, not the list's. A list
//! recorded on an allocator of its own cost 1.08 MB (the allocator's first
//! block of command memory), the same lists recorded one after another on one
//! allocator 0.14 MB each (`allocator_cost`, RX 9060 XT, 2026-11-26), and an
//! allocator keeps its blocks over its reset. Each host list had one of its
//! own, idle ones too (those kept for submissions and the lists of recordings
//! waiting to be used again): 1970 host lists alive, 7.3 GB of private memory
//! made while they were made (Series S, the save after the prologue).
//!
//! D3D12 lets lists record into an allocator one after another, one at a time,
//! and the allocator may be reset once none of its lists will run again. So a
//! list takes an allocator here when it begins to record ([`take`]), and
//! another list may record into it once it is closed ([`closed`]). A list lets
//! go of what it recorded ([`let_go`]) where it reset its own allocator before:
//! at its next reset, or when it is put away after its submission ran. The
//! allocator is reset when the last of its lists lets go, and taken again.
//!
//! A list put away is recorded empty and closed on an allocator of
//! [`Kind::Empty`], so that whatever runs it runs nothing (as an idle list on
//! its own reset allocator did) and the allocators of real commands are not
//! held by idle lists: allocators of empty lists take many more of them.

use std::sync::atomic::{AtomicU64, Ordering::Relaxed};
use std::sync::{Arc, Mutex, OnceLock};

use windows::Win32::Graphics::Direct3D12::{D3D12_COMMAND_LIST_TYPE_DIRECT, ID3D12CommandAllocator, ID3D12Device};

/// What an allocator holds.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum Kind {
    /// Lists' commands.
    Commands = 0,
    /// Lists put away, recorded empty.
    Empty = 1,
}

/// How many lists record into one allocator of commands before it takes no
/// more (0: lists do not share).
pub(crate) fn lists_each() -> usize {
    static EACH: OnceLock<usize> = OnceLock::new();
    *EACH.get_or_init(|| {
        let each = std::env::var("VICTORY_SHARED_ALLOCATORS").ok().and_then(|v| v.trim().parse().ok()).unwrap_or(16);
        if each > 0 {
            tracing::info!(lists_each = each, "host lists share command allocators (VICTORY_SHARED_ALLOCATORS)");
        }
        each
    })
}

/// How many empty lists one allocator of [`Kind::Empty`] takes.
const EMPTY_EACH: usize = 256;

fn most(kind: Kind) -> usize {
    match kind {
        Kind::Commands => lists_each(),
        Kind::Empty => EMPTY_EACH,
    }
}

/// Whether lists share allocators.
pub(crate) fn on() -> bool {
    lists_each() > 0
}

/// Allocators kept for lists to record into, by [`Kind`]: none records into
/// them now, and they take more lists. One reset with no room here is
/// released.
static OPEN: Mutex<[Vec<Arc<Shared>>; 2]> = Mutex::new([Vec::new(), Vec::new()]);
const OPEN_MOST: usize = 256;

/// Allocators made, reset to be used again, released for a dropped list, and
/// lists that recorded into one another list had recorded into first.
static STATS: [AtomicU64; 4] = [const { AtomicU64::new(0) }; 4];

/// An allocator and the lists that hold commands in it.
pub(crate) struct Shared {
    pub(crate) allocator: ID3D12CommandAllocator,
    pub(crate) kind: Kind,
    /// Changed only with [`OPEN`] locked.
    state: Mutex<State>,
}

#[derive(Default)]
struct State {
    /// Lists whose commands are in it (the one recording into it counts).
    users: usize,
    /// Lists recorded into it since its reset.
    recorded: usize,
    /// It is among [`OPEN`].
    open: bool,
    /// A list with commands in it was dropped, not known to have run: it is
    /// never reset for other lists, only released when nobody holds it (as a
    /// dropped list's own allocator was).
    dropped: bool,
}

fn held<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// An allocator for a list about to record into it, alone until [`closed`].
pub(crate) fn take(device: &ID3D12Device, kind: Kind) -> windows::core::Result<Arc<Shared>> {
    let mut open = held(&OPEN);
    if let Some(shared) = open[kind as usize].pop() {
        let mut s = held(&shared.state);
        if s.recorded > 0 {
            STATS[3].fetch_add(1, Relaxed);
        }
        s.open = false;
        s.users += 1;
        s.recorded += 1;
        drop(s);
        return Ok(shared);
    }
    drop(open);
    // SAFETY: plain object creation.
    let allocator: ID3D12CommandAllocator = unsafe { device.CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT)? };
    STATS[0].fetch_add(1, Relaxed);
    Ok(Arc::new(Shared {
        allocator,
        kind,
        state: Mutex::new(State {
            users: 1,
            recorded: 1,
            ..State::default()
        }),
    }))
}

/// The list recording into `shared` was closed: another list may record into
/// it, if it takes more.
pub(crate) fn closed(shared: &Arc<Shared>) {
    let mut open = held(&OPEN);
    let open = &mut open[shared.kind as usize];
    let mut s = held(&shared.state);
    if !s.open && !s.dropped && s.recorded < most(shared.kind) && open.len() < OPEN_MOST {
        s.open = true;
        open.push(shared.clone());
    }
}

/// A list lets go of what it recorded into `shared`: it ran and will not run
/// again (the list's reset, or it is put away), or, `dropped`, the list is
/// dropped. The last list to let go of an allocator resets it for others.
pub(crate) fn let_go(shared: Arc<Shared>, dropped: bool) {
    let mut open = held(&OPEN);
    let open = &mut open[shared.kind as usize];
    let mut s = held(&shared.state);
    s.users = s.users.saturating_sub(1);
    s.dropped |= dropped;
    if s.users > 0 {
        return;
    }
    let reset = !s.dropped && {
        // SAFETY: no list holds commands in it or records into it, and
        // every list that did has run (it let go after its last submission
        // ran).
        unsafe { shared.allocator.Reset() }.is_ok()
    };
    if !reset {
        STATS[2].fetch_add(1, Relaxed);
        if s.open {
            s.open = false;
            open.retain(|o| !Arc::ptr_eq(o, &shared));
        }
        return;
    }
    STATS[1].fetch_add(1, Relaxed);
    s.recorded = 0;
    if !s.open && open.len() < OPEN_MOST {
        s.open = true;
        open.push(shared.clone());
    }
}

/// For the memory line: allocators made, reset to be used again, released for
/// a dropped list, lists that recorded behind another in one, and the
/// allocators kept open now (of commands, of empty lists).
#[cfg(feature = "diagnostics")]
pub(crate) fn stats() -> [u64; 6] {
    let open = held(&OPEN);
    [
        STATS[0].load(Relaxed),
        STATS[1].load(Relaxed),
        STATS[2].load(Relaxed),
        STATS[3].load(Relaxed),
        open[0].len() as u64,
        open[1].len() as u64,
    ]
}

#[cfg(test)]
impl Shared {
    /// Lists holding commands in it, lists recorded since its reset, among the open ones, dropped.
    fn counts(&self) -> (usize, usize, bool, bool) {
        let s = held(&self.state);
        (s.users, s.recorded, s.open, s.dropped)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use windows::Win32::Graphics::Direct3D::D3D_FEATURE_LEVEL_12_0;
    use windows::Win32::Graphics::Direct3D12::D3D12CreateDevice;

    fn device() -> Option<ID3D12Device> {
        let mut device: Option<ID3D12Device> = None;
        // SAFETY: plain device creation (none without a card: the test then checks nothing).
        unsafe { D3D12CreateDevice(None, D3D_FEATURE_LEVEL_12_0, &mut device) }.ok()?;
        device
    }

    /// An allocator is reset for other lists only when the last list holding
    /// commands in it lets go, and never after a list holding commands in it
    /// was dropped.
    #[test]
    fn an_allocator_is_reset_when_its_last_list_lets_go() {
        let Some(device) = device() else { return };
        let a = take(&device, Kind::Commands).unwrap();
        assert_eq!(a.counts(), (1, 1, false, false));
        closed(&a);
        assert!(a.counts().2, "a closed list's allocator takes more lists");
        // A second list on it, as `take` gives the open one to the next list.
        {
            let mut open = held(&OPEN);
            open[Kind::Commands as usize].retain(|o| !Arc::ptr_eq(o, &a));
            let mut s = held(&a.state);
            (s.open, s.users, s.recorded) = (false, s.users + 1, s.recorded + 1);
        }
        closed(&a);
        let_go(a.clone(), false);
        assert_eq!(a.counts(), (1, 2, true, false), "the other list still holds commands in it");
        let_go(a.clone(), false);
        assert_eq!(a.counts(), (0, 0, true, false), "reset, and open for others");
        held(&OPEN)[Kind::Commands as usize].retain(|o| !Arc::ptr_eq(o, &a));

        let b = take(&device, Kind::Commands).unwrap();
        closed(&b);
        let_go(b.clone(), true);
        let (users, _, open, dropped) = b.counts();
        assert_eq!((users, open, dropped), (0, false, true), "a dropped list's allocator is only released");
    }
}