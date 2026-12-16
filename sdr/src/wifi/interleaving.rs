use alloc::vec::Vec;
use super::*;

fn permutation(rate: usize, k: usize) -> usize {
    let bpsc = coded_bits_per_subcarier(rate);
    let cbps = coded_bits_per_ofdm(rate);

    let mut s = 1;
    if bpsc / 2 > 1 { s = bpsc/2; }

    let i = (cbps / 16) * (k % 16) + (k / 16);
    let j = s * (i / s) + ((i+cbps-((16*i)/cbps)) % s);
    j
}

pub fn deinterleave(rate: usize, packet: [bool; 288], out: &mut Vec<[bool;48]>) {
    // `new_packet` is defined very large such that it can tolerate a 48 bytes overflow
    let mut new_packet = [false; 336];

    for k in 0..288 { new_packet[k] = packet[permutation(rate, k)]; }

    let mut index = 0;
    for _ in 0..data_bits_per_ofdm(rate) / 24 {
        let mut batch = [false; 48];
        // No risk of overflow as the `new_packet` is large enough
        for j in 0..48 { batch[j] = new_packet[index+j]; }
        out.push(batch);

        if puntcuring_from_rate(rate) == PUNCTURING_1_2 { index += 48; }
        if puntcuring_from_rate(rate) == PUNCTURING_2_3 { index += 36; }
        if puntcuring_from_rate(rate) == PUNCTURING_3_4 { index += 32; }
    }
}
