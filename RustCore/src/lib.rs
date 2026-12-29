//! Synchronous, read-only image operations. Coordinates refer to a tightly
//! packed, top-left-origin luminance plane supplied by the caller.
#![deny(unsafe_op_in_unsafe_fn)]

pub mod boxes;
pub mod distances;
mod search;

#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct Tone {
    pub index: u32,
    pub tone: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Debug)]
pub struct Region {
    pub width: u32,
    pub height: u32,
    pub left: u32,
    pub top: u32,
    pub right: u32,
    pub bottom: u32,
}

const BAD_ARGUMENT: i64 = -3;
const PIXEL_LIMIT: usize = 4096 * 4096;

fn plane_fits(width: u32, height: u32, count: usize) -> bool {
    (1..=16384).contains(&width)
        && (1..=16384).contains(&height)
        && count <= PIXEL_LIMIT
        && (width as usize).checked_mul(height as usize) == Some(count)
}

#[no_mangle]
pub extern "C" fn vs_abi() -> u32 {
    1
}

#[inline]
fn changed(a: &[u8], b: &[u8], tolerance: u8) -> i64 {
    // A u32 reduction is enough even for the largest supported region.
    let sum: u32 = a
        .iter()
        .zip(b)
        .map(|(x, y)| (x.abs_diff(*y) > tolerance) as u32)
        .sum();
    sum.into()
}

pub fn region_changes(a: &[u8], b: &[u8], r: Region, tolerance: u8) -> Option<i64> {
    if a.len() != b.len()
        || !plane_fits(r.width, r.height, a.len())
        || r.left >= r.right
        || r.top >= r.bottom
        || r.right > r.width
        || r.bottom > r.height
    {
        return None;
    }
    let stride = r.width as usize;
    if r.left == 0 && r.right == r.width {
        let rows = r.top as usize * stride..r.bottom as usize * stride;
        return Some(changed(&a[rows.clone()], &b[rows], tolerance));
    }
    let mut differences = 0;
    for row in r.top..r.bottom {
        let start = row as usize * stride;
        let columns = start + r.left as usize..start + r.right as usize;
        differences += changed(&a[columns.clone()], &b[columns], tolerance);
    }
    Some(differences)
}

/// Count pixels whose absolute difference exceeds tolerance. Negative means invalid input.
/// # Safety
/// Both non-null pointers must be readable for their stated lengths for the duration of the call.
#[no_mangle]
pub unsafe extern "C" fn vs_changed(
    a: *const u8,
    a_len: usize,
    b: *const u8,
    b_len: usize,
    r: Region,
    tolerance: u8,
) -> i64 {
    if a.is_null() || b.is_null() || a_len != b_len || !plane_fits(r.width, r.height, a_len) {
        return BAD_ARGUMENT;
    }
    // SAFETY: the caller supplies borrowed bytes and the dimensions above bound the lengths.
    let (current, previous) = unsafe {
        (
            std::slice::from_raw_parts(a, a_len),
            std::slice::from_raw_parts(b, b_len),
        )
    };
    region_changes(current, previous, r, tolerance).unwrap_or(BAD_ARGUMENT)
}

/// Return the matching patch origin as a row-major index, -1 for missing,
/// -2 for ambiguous and -3 for invalid input. Never guesses a location.
/// # Safety
/// current and pattern must reference initialized read-only slices for this entire call.
#[no_mangle]
pub unsafe extern "C" fn vs_locate(
    current: *const u8,
    count: usize,
    width: u32,
    height: u32,
    pattern: *const Tone,
    n: usize,
    span_x: u32,
    span_y: u32,
    gate: u32,
) -> i64 {
    if current.is_null()
        || pattern.is_null()
        || !pattern.is_aligned()
        || !(1..=512).contains(&n)
        || !plane_fits(width, height, count)
    {
        return BAD_ARGUMENT;
    }
    // SAFETY: lengths, non-nullness, and alignment were checked; the calling wrapper owns the memory.
    let (pixels, template) = unsafe {
        (
            std::slice::from_raw_parts(current, count),
            std::slice::from_raw_parts(pattern, n),
        )
    };
    search::find(pixels, width, height, template, span_x, span_y, gate)
}

/// Return rectangles with four supported sides in a top-to-bottom scan.
/// # Safety
/// The caller must provide a readable pixel slice and a separate writable
/// output range for capacity elements. Neither pointer escapes this call.
#[no_mangle]
pub unsafe extern "C" fn vs_boxes(
    image: *const u8,
    count: usize,
    width: u32,
    height: u32,
    output: *mut Region,
    capacity: usize,
) -> usize {
    if image.is_null()
        || output.is_null()
        || !output.is_aligned()
        || !(1..=256).contains(&capacity)
        || !plane_fits(width, height, count)
    {
        return 0;
    }
    // SAFETY: the input is borrowed from a live plane with validated dimensions.
    let frame = unsafe { std::slice::from_raw_parts(image, count) };
    let rectangles = boxes::controls(frame, width, height, capacity);
    // SAFETY: controls stops at capacity, and caller guarantees writable, disjoint storage.
    unsafe {
        std::ptr::copy_nonoverlapping(rectangles.as_ptr(), output, rectangles.len());
    }
    rectangles.len()
}

#[cfg(feature = "rtc")]
mod rtc;
