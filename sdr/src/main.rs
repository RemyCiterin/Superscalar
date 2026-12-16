#![no_std]
#![no_main]
#![feature(alloc_error_handler)]
#![feature(allocator_api)]
#![feature(alloc_layout_extra)]
#![feature(get_mut_unchecked)]
#![allow(dead_code)]
#![feature(integer_sign_cast)]

#[macro_use]
extern crate alloc;

#[macro_use]
mod printer;
mod params;
mod kalloc;
mod fixed;
mod wifi;
mod demodulation;

use demodulation::frontend::*;
use demodulation::backend::*;
use fixed::*;

use core::{
    arch::{global_asm},
    panic::PanicInfo,
};

use riscv::register;

global_asm!(include_str!("init.s"));

#[panic_handler]
fn panic(info: &PanicInfo) -> ! {
    println!("\x1b[31mKERNEL PANIC:\x1b[0m {info}");
    loop {}
}

use core::sync::atomic::{AtomicBool, Ordering};

use lazy_static::lazy_static;

lazy_static!{
    // Control if the shared ressources has been initialized, thread 0 is in charge of it
    static ref START : AtomicBool = AtomicBool::new(false);
}

use alloc::vec::Vec;

/// Main program function
#[no_mangle]
unsafe extern "C" fn machine_main() -> () {
    // Initialize kernel allocator
    let tp = register::mhartid::read();
    if tp == 0 {
        // Init kernel allocator
        kalloc::init();

        // Inform the other threads that they can start
        START.store(true, Ordering::Release);
    }

    // Wait until all the shared ressources are initialized
    while !START.load(Ordering::Acquire) {}

    let file = include_bytes!("samples.hex");
    let mut samples: Vec<fixed32> = vec![];

    // Parse samples
    for i in 0..file.len() / 3 {
        let mut x = file[i*3];
        let mut y = file[i*3+1];
        x = if '0' as u8 <= x && x <= '9' as u8 { x - '0' as u8 } else { 10 + x - 'a' as u8 };
        y = if '0' as u8 <= y && y <= '9' as u8 { y - '0' as u8 } else { 10 + y - 'a' as u8 };
        let z: i8 = (16*x + y).cast_signed();

        samples.push(fixed32::from_raw((z as i32) * 256));
    }

    use wifi::*;

    let mut phase: usize = 0;
    let sample_rate = 44100;
    let frequency = 2000;

    let mut synchronizer = synchronisation::Synchronizer::new();

    let mut accumulated = vec![];

    for i in 0..samples.len() / 200 {
        let mut acc: complex32 = complex32::new(ZERO,ZERO);

        for j in 0..200 {
            let sample = samples[i*200+j];
            let clk: complex32;
            phase =
                if phase + frequency >= sample_rate { phase + frequency - sample_rate }
                else { phase + 2000 };

            if 4 * phase < 1 * sample_rate { clk = complex32::new(ONE,ONE); }
            else if 4 * phase < 2 * sample_rate { clk = complex32::new(-ONE,ONE); }
            else if 4 * phase < 3 * sample_rate { clk = complex32::new(-ONE,-ONE); }
            else { clk = complex32::new(ONE,-ONE); }
            acc += complex32::new(sample,ZERO) * clk;
        }

        let scale = complex32::new(fixed32::from(16), ZERO);
        accumulated.push(acc / scale);
        let symbol_opt = synchronizer.push(acc / scale);

        if let Some(symbol) = symbol_opt {
            let demapped = mapping::demapping(RATE_6MBPS, &symbol);
            let mut deinterleaved: Vec<[bool;48]> = Vec::new();

            interleaving::deinterleave(RATE_6MBPS, demapped, &mut deinterleaved);

            for buf in deinterleaved.iter() {
                for b in buf.iter() {
                    print!("{:b}", if *b {1} else {0});
                }
            }
            println!();
        }
    }

    let mut wave: [complex32; 64] = [complex32::new(ZERO,ZERO); 64];

    for i in 0..64 {
        wave[i].i = fixed32::cos(PI*fixed32::from(2*i) / fixed32::from(64));
    }

    let fft = fft::fft64(&wave, false);

    for i in 0..64 {
        let rel = fft[i].i.raw() as f32 / 65536.0;
        let img = fft[i].q.raw() as f32 / 65536.0;
        println!("rel: {} img: {}", rel, img);
    }

    let bytes_buffer = include_bytes!("wave.txt");
    let (b1, float_buffer, b2) = bytes_buffer.align_to::<f32>();
    assert!(b1.len() == 0);
    assert!(b2.len() == 0);

    println!("{}", float_buffer.len());

    let mut fixed_buffer = alloc::vec::Vec::<fixed32>::new();
    for x in &float_buffer[0..4096*16] { fixed_buffer.push(fixed32::from(*x)); }
    //for x in float_buffer { fixed_buffer.push(fixed32::from(*x)); }

    println!("{} samples copied", fixed_buffer.len());

    let sample_rate: f32 = 44100. / 8.;
    let freq: f32 = 5000. / 8.;
    let sample_per_symbol: f32 = 100.;
    let decimation: usize = 16;

    let frontend_config = FrontendConfig{
        decimation,
        backman_coefs: 50,
        carrier_freq: fixed32::from(freq),
        carrier_pll_p_gain: fixed32::from(0.1),
        carrier_pll_i_gain: fixed32::from(0.001),
        averager_gain: fixed32::from(0.01),
        sample_rate: fixed32::from(sample_rate),
    };

    let backend_config = BackendConfig{
        sample_rate: fixed32::from(sample_rate),
        symbol_rate: fixed32::from(sample_rate / sample_per_symbol),
        symbol_pll_p_gain: fixed32::from(0.05),
        symbol_pll_i_gain: fixed32::from(0.001),
        decimation,
    };

    let mut frontend = Frontend::new(frontend_config);
    let mut backend = BackendDBPSK::new(backend_config);

    let mut symbols = alloc::vec::Vec::<i8>::new();

    frontend.resize(fixed_buffer.len());

    let mut cycles = riscv::register::mcycle::read();
    let mut instrs = riscv::register::minstret::read();

    //core::arch::asm!(".insn r CUSTOM_0, 0x0, 0x1, x0, x0, x0");
    frontend.run(&fixed_buffer, &mut symbols, &mut backend);
    //core::arch::asm!(".insn r CUSTOM_0, 0x0, 0x1, x0, x0, x0");

    cycles = riscv::register::mcycle::read() - cycles;
    instrs = riscv::register::minstret::read() - instrs;

    println!("frontend finished after {cycles} cycles and {instrs} instructions!");

    for x in symbols {
        if x < 0 { print!("-"); }
        else { print!("{}", x); }
    }

    println!();

    loop {}
}
