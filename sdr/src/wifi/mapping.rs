use crate::fixed::*;
use super::*;

const POSITIONS: [usize; 48] = [
    64-26,64-25,64-24,64-23,64-22,64-20,64-19,64-18,64-17,64-16,64-15,64-14,64-13,64-12,64-11,
    64-10,64-9,64-8,64-6,64-5,64-4,64-3,64-2,64-1,
    1,2,3,4,5,6,8,9,10,11,12,13,14,15,16,17,18,19,20,22,23,24,25,26
];

pub fn demapping(rate: usize, symbol: &[complex32; 64]) -> [bool; 288] {
    let mut ret: [bool; 288] = [false; 288];

    if modulation_from_rate(rate) == BPSK {
        for i in 0..48 {
            let carrier: complex32 = symbol[POSITIONS[i]];
            ret[i] = carrier.i > ZERO;
        }

        return ret;
    }

    if modulation_from_rate(rate) == QPSK {
        for i in 0..48 {
            let carrier: complex32 = symbol[POSITIONS[i]];

            ret[2*i+0] = carrier.i > ZERO;
            ret[2*i+1] = carrier.q > ZERO;
        }

        return ret;
    }

    unimplemented!();
}
