pub mod fft;
pub mod equalisation;
pub mod synchronisation;
pub mod interleaving;
pub mod mapping;

pub const BPSK: usize = 1;
pub const QPSK: usize = 2;
pub const QAM16: usize = 4;
pub const QAM64: usize = 6;

pub const RATE_6MBPS: usize = 0b1011;
pub const RATE_9MBPS: usize = 0b1111;
pub const RATE_12MBPS: usize = 0b1010;
pub const RATE_18MBPS: usize = 0b1110;
pub const RATE_24MBPS: usize = 0b1001;
pub const RATE_36MBPS: usize = 0b1101;
pub const RATE_48MBPS: usize = 0b1000;
pub const RATE_54MBPS: usize = 0b1100;

pub const PUNCTURING_1_2: usize = 6;
pub const PUNCTURING_2_3: usize = 8;
pub const PUNCTURING_3_4: usize = 9;

pub const PILOT_WIDTH: usize = 127;
pub const PILOT_RESET: u128 = 0xe275a0abd218d4cf928b9bbf6cb08f;

pub fn puntcuring_from_rate(rate: usize) -> usize {
    if rate == RATE_6MBPS { return PUNCTURING_1_2; }
    if rate == RATE_9MBPS { return PUNCTURING_3_4; }
    if rate == RATE_12MBPS { return PUNCTURING_1_2; }
    if rate == RATE_18MBPS { return PUNCTURING_3_4; }
    if rate == RATE_24MBPS { return PUNCTURING_1_2; }
    if rate == RATE_36MBPS { return PUNCTURING_3_4; }
    if rate == RATE_48MBPS { return PUNCTURING_2_3; }
    if rate == RATE_54MBPS { return PUNCTURING_3_4; }
    return 0;
}

pub fn modulation_from_rate(rate: usize) -> usize {
    if rate == RATE_6MBPS { return BPSK; }
    if rate == RATE_9MBPS { return BPSK; }
    if rate == RATE_12MBPS { return QPSK; }
    if rate == RATE_18MBPS { return QPSK; }
    if rate == RATE_24MBPS { return QAM16; }
    if rate == RATE_36MBPS { return QAM16; }
    if rate == RATE_48MBPS { return QAM64; }
    if rate == RATE_54MBPS { return QAM64; }
    return 0;
}

pub fn coded_bits_per_subcarier(rate: usize) -> usize {
    return modulation_from_rate(rate);
}

pub fn coded_bits_per_ofdm(rate: usize) -> usize {
    return 48 * coded_bits_per_subcarier(rate);
}

pub fn data_bits_per_ofdm(rate: usize) -> usize {
    return (coded_bits_per_ofdm(rate) * puntcuring_from_rate(rate)) / 12;
}

pub fn puncturing_mask(puncturing: usize) -> (usize, usize) {
    if puncturing == PUNCTURING_1_2 { return (0b11111111, 0b11111111); }
    if puncturing == PUNCTURING_2_3 { return (0b111111, 0b010101); }
    return (0b011011011, 0b101101101);
}

use crate::fixed::*;
pub fn gen_long_sequence() -> [complex32; 64] {
    let x = complex32::new(ONE,ZERO);
    let z = complex32::new(ZERO,ZERO);
    return [
      z,x,-x,-x,x,x,-x,x,-x,x,-x,-x,-x,-x,-x,x,
      x,-x,-x,x,-x,x,-x,x,x,x,x,z,z,z,z,z,
      z,z,z,z,z,z,x,x,-x,-x,x,x,-x,x,-x,x,
      x,x,x,x,x,-x,-x,x,x,-x,x,-x,x,x,x,x,
    ];
}

pub fn gen_sort_sequence() -> [complex32; 64] {
    let mut ret = [complex32::new(ZERO,ZERO); 64];
    let r = complex32::new(ONE,ZERO);
    let j = complex32::new(ZERO,ONE);
    ret[64-24] = r + j;
    ret[64-20] = -r + j;
    ret[64-16] = -r - j;
    ret[64-12] = r - j;
    ret[64-8] = -r - j;
    ret[64-4] = r - j;
    ret[4] = r - j;
    ret[8] = -r - j;
    ret[12] = r - j;
    ret[16] = -r - j;
    ret[20] = -r + j;
    ret[24] = r + j;

    for i in 0..64 {
        ret[i] *= complex32::new(fixed32::from(1.472), ZERO);
    }

    return ret;
}
