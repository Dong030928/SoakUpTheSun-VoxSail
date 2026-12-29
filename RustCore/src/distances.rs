//! Scores dense 8-bit feature vectors by their exact L1 distance.
//! Coefficients and all decision thresholds stay with the caller.
use std::slice;

pub fn distances(input: &[u8], row: &[u8], output: &mut [u32]) -> bool {
    if row.is_empty()
        || row.len() > 4096
        || input.is_empty()
        || input.len() > 16 * 1024 * 1024
        || row.len().checked_mul(output.len()) != Some(input.len())
    {
        return false;
    }
    for (candidate, slot) in input.chunks_exact(row.len()).zip(output.iter_mut()) {
        *slot = candidate
            .iter()
            .zip(row)
            .map(|(&a, &b)| a.abs_diff(b) as u32)
            .sum();
    }
    true
}

/// # Safety
/// Input buffers must remain alive and readable for the declared sizes.
/// Output is writable, aligned, initialized, and disjoint from both inputs.
#[no_mangle]
pub unsafe extern "C" fn vs_row_distances(
    input: *const u8,
    count: usize,
    row: *const u8,
    width: usize,
    out: *mut u32,
    rows: usize,
) -> usize {
    if input.is_null()
        || row.is_null()
        || out.is_null()
        || !(1..=4096).contains(&width)
        || !(1..=16 * 1024 * 1024).contains(&count)
        || rows.checked_mul(width) != Some(count)
        || !out.is_aligned()
    {
        return 0;
    }
    let matrix = unsafe { slice::from_raw_parts(input, count) };
    let query = unsafe { slice::from_raw_parts(row, width) };
    let target = unsafe { slice::from_raw_parts_mut(out, rows) };
    if distances(matrix, query, target) {
        rows
    } else {
        0
    }
}
