//! Detect closed axis-aligned controls on a local luminance map. A horizontal
//! contrast edge is only a proposal. Both vertical sides must persist across
//! nearly the full height. Coordinates are exclusive at the bottom and right.
use crate::{plane_fits, Region};

#[derive(Copy, Clone)]
struct Bar {
    a: usize,
    b: usize,
    y: usize,
}

fn vertical_support(p: &[u8], stride: usize, s: Bar, bottom: usize, x: usize) -> bool {
    let lo = x.saturating_sub(3);
    let hi = (x + 3).min(stride - 1);
    let mut good = 0;
    let rows = (bottom - s.y).min(24);
    for k in 0..rows {
        let y = s.y + (k * (bottom - s.y) + rows / 2) / rows;
        let offset = y * stride;
        let line = &p[offset + lo..=offset + hi];
        if line.windows(2).any(|v| v[0].abs_diff(v[1]) >= 24) {
            good += 1;
        }
    }
    good + 1 >= rows
}

pub fn controls(p: &[u8], width: u32, height: u32, limit: usize) -> Vec<Region> {
    let mut found: Vec<Region> = Vec::new();
    if !(1..=256).contains(&limit)
        || width < 30
        || height < 14
        || !plane_fits(width, height, p.len())
    {
        return found;
    }
    let w = width as usize;
    let h = height as usize;
    let minimum = (w / 60).max(17);
    let mut active: Vec<Bar> = Vec::new();
    let mut work = 0;
    for y in 1..h {
        let start = y * w;
        let row = &p[start..start + w];
        let prior = &p[start - w..start];
        let mut x = 0;
        while x < w {
            if row[x].abs_diff(prior[x]) < 26 {
                x += 1;
                continue;
            }
            let left = x;
            x += 1;
            while x < w && row[x].abs_diff(prior[x]) >= 26 {
                x += 1;
            }
            let length = x - left;
            if length < minimum || length > w * 3 / 4 {
                continue;
            }
            let bar = Bar { a: left, b: x, y };
            work += active.len();
            if work > 1_200_000 || active.len() > 4000 {
                return found;
            }
            for &top in active.iter().rev() {
                let dy = y - top.y;
                if dy > (h / 3).max(16) {
                    break;
                }
                if dy < 10
                    || top.a.abs_diff(left) > 3
                    || top.b.abs_diff(x) > 3
                    || length * 4 < 3 * dy
                    || length > dy * 25
                {
                    continue;
                }
                if found.iter().any(|r| {
                    (r.left as usize).abs_diff(left) < 4
                        && (r.top as usize).abs_diff(top.y) < 4
                        && (r.right as usize).abs_diff(x) < 4
                        && (r.bottom as usize).abs_diff(y) < 4
                }) {
                    continue;
                }
                if !vertical_support(p, w, top, y, left) || !vertical_support(p, w, top, y, x) {
                    continue;
                }
                found.push(Region {
                    width,
                    height,
                    left: left as u32,
                    top: top.y as u32,
                    right: x as u32,
                    bottom: y as u32,
                });
                if found.len() >= limit {
                    return found;
                }
            }
            active.push(bar);
        }
        if y % 32 == 0 {
            active.retain(|b| y - b.y <= h / 3 + 1);
        }
    }
    found
}
