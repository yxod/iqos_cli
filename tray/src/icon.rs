//! Tray icon: today's count in white on a colored rounded square.

use tray_icon::Icon;

#[derive(Clone, Copy)]
pub enum Tone {
    Idle,
    Ok,
    Near,
    Over,
}

impl Tone {
    fn rgb(self) -> [u8; 3] {
        match self {
            Tone::Idle => [110, 116, 126],
            Tone::Ok => [46, 125, 230],
            Tone::Near => [240, 140, 20],
            Tone::Over => [220, 50, 50],
        }
    }
}

/// 3×5 pixel digits, one row per byte (bits 2..0 = left..right).
const DIGITS: [[u8; 5]; 10] = [
    [0b111, 0b101, 0b101, 0b101, 0b111],
    [0b010, 0b110, 0b010, 0b010, 0b111],
    [0b111, 0b001, 0b111, 0b100, 0b111],
    [0b111, 0b001, 0b111, 0b001, 0b111],
    [0b101, 0b101, 0b111, 0b001, 0b001],
    [0b111, 0b100, 0b111, 0b001, 0b111],
    [0b111, 0b100, 0b111, 0b101, 0b111],
    [0b111, 0b001, 0b001, 0b001, 0b001],
    [0b111, 0b101, 0b111, 0b101, 0b111],
    [0b111, 0b101, 0b111, 0b001, 0b111],
];

const SIZE: usize = 32;

pub fn pixels(count: usize, tone: Tone) -> Vec<u8> {
    let mut px = vec![0u8; SIZE * SIZE * 4];
    let [r, g, b] = tone.rgb();
    // Rounded square background (radius 7) with a soft anti-aliased edge.
    let radius = 7.0f32;
    for y in 0..SIZE {
        for x in 0..SIZE {
            let (fx, fy) = (x as f32 + 0.5, y as f32 + 0.5);
            let cx = fx.clamp(radius, SIZE as f32 - radius);
            let cy = fy.clamp(radius, SIZE as f32 - radius);
            let d = ((fx - cx).powi(2) + (fy - cy).powi(2)).sqrt();
            let a = (radius + 0.5 - d).clamp(0.0, 1.0);
            let i = (y * SIZE + x) * 4;
            px[i..i + 4].copy_from_slice(&[r, g, b, (a * 255.0) as u8]);
        }
    }
    // Digits.
    let text = if count > 999 { "999".to_string() } else { count.to_string() };
    let scale = if text.len() >= 3 { 3 } else { 4 };
    let gap = if text.len() >= 3 { 1 } else { 2 };
    let w = text.len() * 3 * scale + (text.len() - 1) * gap;
    let h = 5 * scale;
    let (ox, oy) = ((SIZE - w) / 2, (SIZE - h) / 2);
    for (n, ch) in text.bytes().enumerate() {
        let glyph = DIGITS[(ch - b'0') as usize];
        let gx = ox + n * (3 * scale + gap);
        for (row, bits) in glyph.iter().enumerate() {
            for col in 0..3 {
                if bits & (0b100 >> col) == 0 {
                    continue;
                }
                for dy in 0..scale {
                    for dx in 0..scale {
                        let (x, y) = (gx + col * scale + dx, oy + row * scale + dy);
                        let i = (y * SIZE + x) * 4;
                        px[i..i + 4].copy_from_slice(&[255, 255, 255, 255]);
                    }
                }
            }
        }
    }
    px
}

pub fn render(count: usize, tone: Tone) -> Icon {
    Icon::from_rgba(pixels(count, tone), SIZE as u32, SIZE as u32).expect("valid icon size")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn digits_fit() {
        for n in [0, 7, 15, 99, 100, 999, 1500] {
            let p = pixels(n, Tone::Ok);
            assert_eq!(p.len(), SIZE * SIZE * 4);
        }
        if let Some(dir) = std::env::var_os("ICON_DUMP") {
            for (n, t, name) in [(0, Tone::Idle, "idle"), (7, Tone::Ok, "ok"), (13, Tone::Near, "near"), (18, Tone::Over, "over"), (120, Tone::Ok, "big")] {
                std::fs::write(std::path::Path::new(&dir).join(format!("{name}.rgba")), pixels(n, t)).unwrap();
            }
        }
    }
}
