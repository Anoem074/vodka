//! Offline model of subrender::track_cell. No guest addresses or timing data.
//! Run with rustc --edition 2024 --test and an isolated output directory.
const SOURCE: &str = include_str!("../../apps/larp/src/subrender.rs");
const CURRENT_CACHE_LEN: usize = 4096;

fn replay(stride: usize, records: usize, fold_page: bool) -> (usize, usize, usize) {
    replay_with_cache::<CURRENT_CACHE_LEN>(stride, records, fold_page)
}

fn replay_with_cache<const N: usize>(
    stride: usize, records: usize, fold_page: bool,
) -> (usize, usize, usize) {
    let mut tls = [None; N];
    let mut shards = [0usize; 64];
    for _ in 0..8 {
        for i in 0..records {
            let entry = 0x1000_0000usize + i * stride;
            let hash = (entry >> 4) as u64;
            let slot = (hash.wrapping_mul(0x9e37_79b9_7f4a_7c15) >> (64 - N.ilog2())) as usize;
            if tls[slot] != Some(entry) {
                tls[slot] = Some(entry);
                let line = entry >> 6;
                let key = if fold_page { line ^ (line >> 6) } else { line };
                shards[key & 63] += 1;
            }
        }
    }
    (
        shards.iter().sum(),
        shards.iter().filter(|&&n| n != 0).count(),
        *shards.iter().max().unwrap(),
    )
}

#[test]
fn assumptions_match_current_record_lookup() {
    for fragment in [
        "const SHARDS: usize = 64;",
        "const TRACK_CACHE_LEN: usize = 4096;",
        "cache_slot((entry >> 4) as u64, TRACK_CACHE_LEN)",
        "hash.wrapping_mul(0x9e37_79b9_7f4a_7c15) >> (64 - len.ilog2())",
        "TRACK[(entry >> 6) & (SHARDS - 1)]",
    ] {
        assert!(
            SOURCE.contains(fragment),
            "update replay model for {fragment}"
        );
    }
}

#[test]
fn stride_and_working_set_sweep() {
    assert_eq!(replay(64, 1, false), (1, 1, 1));
    for n in [64, 256, 512] {
        for stride in [64, 128, 256, 512, 1024, 4096] {
            let (misses, touched, peak) = replay(stride, n, false);
            let (legacy_misses, _, _) = replay_with_cache::<256>(stride, n, false);
            let (same, _, folded) = replay(stride, n, true);
            assert_eq!(misses, same);
            assert!((n..=8 * n).contains(&misses));
            assert!(misses <= legacy_misses, "records={n}, stride={stride}");
            assert_eq!(touched, 4096 / stride);
            println!(
                "records={n} stride={stride} accesses={} legacy_fallback={legacy_misses} fallback={misses} shards={touched} peak={peak} folded_peak={folded}",
                8 * n
            );
        }
    }
}

#[test]
fn page_folding_can_also_create_a_hot_shard() {
    // At 65 cache lines of stride the low six line bits mirror the
    // low six page bits for the first 64 entries.
    assert_eq!(replay(4160, 64, false).1, 64);
    assert_eq!(replay(4160, 64, true).1, 1);
    assert_eq!(replay(4096, 64, false).1, 1);
    assert_eq!(replay(4096, 64, true).1, 64);
}
