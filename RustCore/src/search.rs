use crate::{plane_fits, Tone, BAD_ARGUMENT};

/// Only score placements that pass the same early bounds as the baseline.
/// The first trace value is usually a high-contrast feature. Filter 16
/// adjacent candidates together before touching the rest of the pattern.
pub(crate) fn find(
    image: &[u8],
    width: u32,
    height: u32,
    tones: &[Tone],
    w: u32,
    h: u32,
    gate: u32,
) -> i64 {
    if !plane_fits(width, height, image.len())
        || !(1..=width).contains(&w)
        || !(1..=height).contains(&h)
        || !(1..=512).contains(&tones.len())
        || !(1..=255).contains(&gate)
        || tones
            .iter()
            .any(|p| p.tone > 255 || p.index % width >= w || p.index / width >= h)
    {
        return BAD_ARGUMENT;
    }
    let n = tones.len() as u32;
    let budget = gate * n;
    let first_limit = (gate * 12).min(budget).min(255) as u8;
    let first = tones[0];
    let filter = |x: u8| x.abs_diff(first.tone as u8) <= first_limit;
    let positions = (width - w + 1) as usize;
    let stride = width as usize;
    let mut best = budget + 1;
    let mut runner_up = u32::MAX;
    let mut origin = (usize::MAX, usize::MAX);

    for y in 0..=(height - h) as usize {
        let line = y * stride;
        let anchor = line + first.index as usize;
        let candidates = &image[anchor..anchor + positions];
        let mut score = |x: usize| {
            let base = line + x;
            let mut cost = 0;
            for (slot, tone) in tones.iter().enumerate() {
                let offset = base + tone.index as usize;
                let value = image[offset];
                cost += u32::from(value.abs_diff(tone.tone as u8));
                if cost > budget || (slot < 12 && cost > gate * (slot as u32 + 4) * 3) {
                    return;
                }
            }
            let distinct = origin.0.abs_diff(x) > 2 || origin.1.abs_diff(y) > 2;
            if cost < best {
                if distinct {
                    runner_up = best;
                }
                best = cost;
                origin = (x, y);
            } else if distinct {
                runner_up = runner_up.min(cost);
            }
        };
        let mut blocks = candidates.chunks_exact(16);
        for (i, batch) in blocks.by_ref().enumerate() {
            // A scalar bitset also lets LLVM vectorize the filtering pass on ARM and x64.
            let mut possible = 0u32;
            for (lane, value) in batch.iter().enumerate() {
                possible |= (filter(*value) as u32) << lane;
            }
            while possible != 0 {
                score(i * 16 + possible.trailing_zeros() as usize);
                possible &= possible - 1;
            }
        }
        let tail = blocks.remainder();
        for (i, p) in tail.iter().enumerate() {
            if filter(*p) {
                score(positions - tail.len() + i);
            }
        }
    }
    if best > budget {
        -1
    } else if runner_up <= budget && runner_up - best < n * 4 {
        -2
    } else {
        (origin.1 * stride + origin.0) as i64
    }
}
