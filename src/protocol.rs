//! IQOS SCP frames, shared by USB and Bluetooth.
//!
//! A frame starts with a 0x00 prefix, byte [1] is the address (0xC0 charger case, 0xC9 holder) and
//! byte [2] is the header: 0x80 = response, 0x20 = error, 0x10 = extended frame (length in [3],
//! CRC-16 little-endian at the end). Classic frames end with CRC-8 and have a fixed length.
//! Both checksums are computed from byte [2], so the address can change without recomputing.

use std::collections::BTreeMap;

/// Telemetry request: 8-byte records of extended id 0x0101, addressed to the charger case.
pub const TELEMETRY_CASE: [u8; 8] = [0x00, 0xC0, 0x10, 0x02, 0x01, 0x01, 0x75, 0xD6];
/// Same request addressed to the holder (answers only while docked in the case).
pub const TELEMETRY_HOLDER: [u8; 8] = [0x00, 0xC9, 0x10, 0x02, 0x01, 0x01, 0x75, 0xD6];

/// Classic register read `get(net, reg)`: `[00, net, reg & 3, reg >> 2, crc8]`.
pub fn register_read(net: u8, reg: u16) -> [u8; 5] {
    register_read_const(net, reg)
}

/// Holder serial number (ASCII). Read-only.
pub const HOLDER_SERIAL: [u8; 5] = register_read_const(0xC9, 0x0C);
/// Charger case serial number (ASCII). Read-only.
pub const CASE_SERIAL: [u8; 5] = register_read_const(0xC0, 0x0C);
// Battery over USB: not known yet. C0:8E and C9:90 look like percentages but are the case and holder LED brightness
// (the iqos crate's brightness command writes them), so over USB there is no battery reading; Bluetooth has it.

const fn register_read_const(net: u8, reg: u16) -> [u8; 5] {
    let a = [(reg & 3) as u8, (reg >> 2) as u8];
    // crc8 over the two address bytes, computed at compile time.
    let mut crc: u8 = 0;
    let mut i = 0;
    while i < 2 {
        crc ^= a[i];
        let mut b = 0;
        while b < 8 {
            crc = if crc & 0x80 != 0 { (crc << 1) ^ 0x07 } else { crc << 1 };
            b += 1;
        }
        i += 1;
    }
    [0x00, net, a[0], a[1], crc]
}

/// Payload of a successful classic register answer (between the header and the CRC).
pub fn register_payload(f: &[u8]) -> Option<&[u8]> {
    if f.len() < 5 || is_extended(f) || is_device_error(f) || f[2] & 0x80 == 0 || !is_valid(f) {
        return None;
    }
    Some(&f[4..f.len() - 1])
}

/// ASCII text from a register payload (stops at the first NUL, keeps printable characters).
pub fn payload_ascii(p: &[u8]) -> Option<String> {
    let s: String = p.iter().take_while(|&&b| b != 0).filter(|b| b.is_ascii_graphic()).map(|&b| b as char).collect();
    (!s.is_empty()).then_some(s)
}

/// A percentage from a register payload (u16 LE, 0–100).
pub fn payload_percent(p: &[u8]) -> Option<u8> {
    let v = u16::from_le_bytes([*p.first()?, *p.get(1)?]);
    (v <= 100).then_some(v as u8)
}

pub fn is_extended(f: &[u8]) -> bool {
    f.len() > 2 && f[2] & 0x10 != 0
}

pub fn crc8(bytes: &[u8]) -> u8 {
    let mut crc: u8 = 0;
    for &b in bytes {
        crc ^= b;
        for _ in 0..8 {
            crc = if crc & 0x80 != 0 { (crc << 1) ^ 0x07 } else { crc << 1 };
        }
    }
    crc
}

/// CRC-16/OPENSAFETY-B (poly 0x755B, init 0).
pub fn crc16(bytes: &[u8]) -> u16 {
    let mut crc: u16 = 0;
    for &b in bytes {
        crc ^= (b as u16) << 8;
        for _ in 0..8 {
            crc = if crc & 0x8000 != 0 { (crc << 1) ^ 0x755B } else { crc << 1 };
        }
    }
    crc
}

/// Length and checksum check of a whole frame.
pub fn is_valid(f: &[u8]) -> bool {
    if f.first() != Some(&0) || f.len() < 5 {
        return false;
    }
    if is_extended(f) {
        let end = 4 + f[3] as usize;
        if f.len() != end + 2 {
            return false;
        }
        return crc16(&f[2..end]) == u16::from_le_bytes([f[end], f[end + 1]]);
    }
    let lengths = [5usize, 9, 19, 29];
    if f.len() != lengths[((f[2] >> 2) & 3) as usize] {
        return false;
    }
    crc8(&f[2..f.len() - 1]) == f[f.len() - 1]
}

/// Is `r` the response to command `c`?
pub fn matches(c: &[u8], r: &[u8]) -> bool {
    if r.len() <= 3 || r[2] & 0x80 == 0 || is_extended(c) != is_extended(r) {
        return false;
    }
    if is_extended(c) {
        return c.len() >= 8 && r.len() >= 8 && c[2] & 0x1F == r[2] & 0x1F && c[4] == r[4] && c[5] == r[5];
    }
    c[2] & 3 == r[2] & 3 && c[3] == r[3]
}

pub fn is_device_error(r: &[u8]) -> bool {
    r.len() > 2 && r[2] & 0x20 != 0
}

/// Telemetry records: tag (byte 7) → value (bytes 4–5, little-endian).
pub fn telemetry_counters(f: &[u8]) -> Option<BTreeMap<u8, u32>> {
    if !is_extended(f) || f.len() < 8 || f[4] != 0x01 || f[5] != 0x01 {
        return None;
    }
    let payload = &f[6..f.len() - 2];
    if !payload.len().is_multiple_of(8) {
        return None;
    }
    Some(payload.chunks(8).map(|r| (r[7], u16::from_le_bytes([r[4], r[5]]) as u32)).collect())
}

pub fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02X}")).collect::<Vec<_>>().join(" ")
}

/// Rebuilds frames from BLE notifications: the first byte of each is the number of parts still to come.
#[derive(Default)]
pub struct BleAssembler {
    bytes: Vec<u8>,
    remaining: Option<u8>,
}

impl BleAssembler {
    pub fn reset(&mut self) {
        self.bytes.clear();
        self.remaining = None;
    }

    /// Returns a whole frame (with the 0x00 prefix) or `None` while waiting for more parts.
    pub fn push(&mut self, chunk: &[u8]) -> Option<Vec<u8>> {
        let left = *chunk.first()?;
        if self.remaining.is_none() && left == 0 {
            return Some(chunk.to_vec()); // the whole frame in one notification
        }
        if let Some(prev) = self.remaining {
            if prev.wrapping_sub(1) != left {
                self.reset(); // numbering broke
                return None;
            }
        }
        if self.bytes.is_empty() {
            self.bytes.push(0);
        }
        self.bytes.extend_from_slice(&chunk[1..]);
        self.remaining = Some(left);
        if left != 0 {
            return None;
        }
        let out = std::mem::take(&mut self.bytes);
        self.reset();
        Some(out)
    }
}

/// USB: SCP frames travel in 64-byte HID reports.
/// 0x3F — whole frame `[3F, len, frame without prefix]`;
/// 0x40 — segmented `[40, len+1, (0x80 if first) | parts left, data]`.
pub mod usb {
    pub const VENDOR_ID: u16 = 0x2759;
    pub const REPORT_SIZE: usize = 64;

    pub fn encode(command: &[u8]) -> Option<[u8; REPORT_SIZE]> {
        if command.first() != Some(&0) || command.len() - 1 > REPORT_SIZE - 2 {
            return None;
        }
        let body = &command[1..];
        let mut r = [0u8; REPORT_SIZE];
        r[0] = 0x3F;
        r[1] = body.len() as u8;
        r[2..2 + body.len()].copy_from_slice(body);
        Some(r)
    }

    #[derive(Default)]
    pub struct Collector {
        data: Vec<u8>,
        next: Option<u8>,
    }

    impl Collector {
        /// Takes a report (report id first). Returns a whole frame with the 0x00 prefix.
        pub fn push(&mut self, r: &[u8]) -> Option<Vec<u8>> {
            if r.len() < 3 {
                return None;
            }
            match r[0] {
                0x3F => {
                    let n = r[1] as usize;
                    if n == 1 && r[2] == 0 {
                        return None; // empty idle report
                    }
                    if n < 4 || n + 2 > r.len() {
                        return None;
                    }
                    let mut f = vec![0];
                    f.extend_from_slice(&r[2..2 + n]);
                    Some(f)
                }
                0x40 => {
                    if r.len() < 4 {
                        return None;
                    }
                    let n = r[1] as usize;
                    if n < 2 || n + 2 > r.len() {
                        return None;
                    }
                    let first = r[2] & 0x80 != 0;
                    let id = r[2] & 0x7F;
                    if first {
                        self.data.clear();
                        self.next = Some(id);
                    }
                    if self.next != Some(id) {
                        self.data.clear();
                        self.next = None;
                        return None;
                    }
                    self.data.extend_from_slice(&r[3..n + 2]);
                    if id == 0 {
                        self.next = None;
                        let mut f = vec![0];
                        f.append(&mut self.data);
                        return Some(f);
                    }
                    self.next = Some(id - 1);
                    None
                }
                _ => None,
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Real ILUMA i PRIME answer over USB to the 0xC0 telemetry command.
    const PRIME: [u8; 48] = [
        0x00, 0xC0, 0x90, 0x2A, 0x01, 0x01, 0x00, 0x00, 0x00, 0x00, 0xE2, 0x0D, 0x00, 0x1E, 0x01, 0x00, 0x00, 0x00,
        0xA6, 0x02, 0x00, 0x1D, 0x02, 0x00, 0x00, 0x00, 0x4F, 0x04, 0x00, 0x17, 0x03, 0x00, 0x00, 0x00, 0x5A, 0x00,
        0x00, 0x18, 0x04, 0x00, 0x00, 0x00, 0x07, 0x00, 0x00, 0x14, 0xDE, 0x8D,
    ];
    /// Holder (0xC9) telemetry answer.
    const HOLDER: [u8; 40] = [
        0x00, 0x08, 0x90, 0x22, 0x01, 0x01, 0x00, 0x00, 0x00, 0x00, 0x0d, 0x05, 0x00, 0x8e, 0x01, 0x00, 0x00, 0x00,
        0x6c, 0x04, 0x00, 0x20, 0x02, 0x00, 0x00, 0x00, 0x32, 0x04, 0x00, 0x17, 0x03, 0x00, 0x00, 0x00, 0x18, 0x00,
        0x00, 0x18, 0xb2, 0x28,
    ];

    #[test]
    fn register_read_frame() {
        // get(0xC0, 0x84) — battery temperature, as seen in the USB captures.
        assert_eq!(register_read(0xC0, 0x84), [0x00, 0xC0, 0x00, 0x21, 0xE7]);
        assert!(is_valid(&register_read(0xC9, 0x85)));
    }

    #[test]
    fn register_answers() {
        // A percentage-like value, a serial-like ASCII payload, and an error frame.
        let batt = [0x00, 0x08, 0x87, 0x24, 0x64, 0x00, 0x00, 0x00];
        let mut batt = batt.to_vec();
        batt.push(crc8(&batt[2..]));
        assert_eq!(register_payload(&batt).and_then(payload_percent), Some(100));
        let mut text = vec![0x00, 0x08, 0x8B, 0x03];
        text.extend_from_slice(b"ABC123XYZ00000");
        text.push(crc8(&text[2..]));
        assert_eq!(register_payload(&text).and_then(payload_ascii).as_deref(), Some("ABC123XYZ00000"));
        let err = [0x00, 0xC0, 0xA4, 0x24, 0x02, 0x00, 0x00, 0x00, 0xB4];
        assert!(register_payload(&err).is_none());
        // 0xC0:0x8E is the brightness register (same frame as the iqos crate's brightness read), not a battery.
        assert_eq!(register_read(0xC0, 0x8E), [0x00, 0xC0, 0x02, 0x23, 0xC3]);
    }

    #[test]
    fn checksums() {
        assert!(is_valid(&TELEMETRY_HOLDER));
        assert!(is_valid(&HOLDER));
        assert!(is_valid(&[0x00, 0xC0, 0x00, 0x21, 0xE7]));
        let mut bad = HOLDER;
        bad[10] ^= 1;
        assert!(!is_valid(&bad));
    }

    #[test]
    fn prime_counters() {
        assert!(is_valid(&PRIME) && matches(&TELEMETRY_CASE, &PRIME));
        let c = telemetry_counters(&PRIME).unwrap();
        assert_eq!(c, BTreeMap::from([(0x1E, 3554), (0x1D, 678), (0x17, 1103), (0x18, 90), (0x14, 7)]));
    }

    #[test]
    fn holder_counters() {
        assert!(matches(&TELEMETRY_HOLDER, &HOLDER));
        let c = telemetry_counters(&HOLDER).unwrap();
        assert_eq!((c[&0x8E], c[&0x20], c[&0x17], c[&0x18]), (1293, 1132, 1074, 24));
    }

    #[test]
    fn ble_assembly() {
        let body = &HOLDER[1..];
        let mut a = BleAssembler::default();
        let parts: Vec<Vec<u8>> = vec![
            [&[2u8][..], &body[0..19]].concat(),
            [&[1u8][..], &body[19..38]].concat(),
            [&[0u8][..], &body[38..]].concat(),
        ];
        let mut out = None;
        for p in &parts {
            out = a.push(p).or(out);
        }
        assert_eq!(out.unwrap(), HOLDER.to_vec());
        assert_eq!(BleAssembler::default().push(&HOLDER).unwrap(), HOLDER.to_vec());
    }

    #[test]
    fn usb_framing() {
        let r = usb::encode(&TELEMETRY_HOLDER).unwrap();
        assert_eq!(&r[..9], &[0x3f, 0x07, 0xc9, 0x10, 0x02, 0x01, 0x01, 0x75, 0xd6]);
        let body = &HOLDER[1..];
        let mut whole = [0u8; 64];
        whole[0] = 0x3F;
        whole[1] = body.len() as u8;
        whole[2..2 + body.len()].copy_from_slice(body);
        let mut c = usb::Collector::default();
        assert_eq!(c.push(&whole).unwrap(), HOLDER.to_vec());
        let mut idle = [0u8; 64];
        idle[0] = 0x3F;
        idle[1] = 1;
        assert!(c.push(&idle).is_none());
        // Segmented answer in two reports.
        let mut s1 = vec![0x40, 21, 0x81];
        s1.extend_from_slice(&body[..20]);
        s1.resize(64, 0);
        let mut s2 = vec![0x40, (body.len() - 20 + 1) as u8, 0x00];
        s2.extend_from_slice(&body[20..]);
        s2.resize(64, 0);
        let mut c2 = usb::Collector::default();
        assert!(c2.push(&s1).is_none());
        assert_eq!(c2.push(&s2).unwrap(), HOLDER.to_vec());
    }
}
