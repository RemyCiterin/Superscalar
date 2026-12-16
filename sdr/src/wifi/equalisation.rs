use crate::fixed::*;
use super::*;

pub struct Equalisation {
    correction: [complex32; 64],
    pilot: u128,
}

impl Equalisation {
    pub fn new() -> Self {
        return Self {
            correction: [complex32::new(ZERO, ZERO); 64],
            pilot: PILOT_RESET
        };
    }

    pub fn set_ltf(&mut self, ltf: &[complex32; 64]) {
        let long_seq = gen_long_sequence();
        let fft = fft::fft64(ltf, false);

        for i in 0..64 {
            self.correction[i] = long_seq[i] / fft[i];
        }
    }

    pub fn run(&mut self, reset: bool, fft: &mut [complex32; 64]) {
        if reset { self.pilot = PILOT_RESET; }

        for i in 0..64 { fft[i] *= self.correction[i]; }

        let one = complex32::new(ONE, ZERO);
        let pilot_sign = if self.pilot & 1 != 0 { one } else { -one };

        fft[7] *= pilot_sign;
        fft[21] *= -pilot_sign;
        fft[64-7] *= pilot_sign;
        fft[64-21] *= pilot_sign;

        self.pilot = (self.pilot >> 1) + ((self.pilot & 1) << (PILOT_WIDTH - 1));

        let acc = fft[7] + fft[21] + fft[64-7] + fft[64-21];
        let angle = fixed32::atan2(acc.q, acc.i);
        let rotation =
            complex32::new(fixed32::cos(angle), -fixed32::sin(angle));

        for i in 0..64 { fft[i] *= rotation; }
    }
}
