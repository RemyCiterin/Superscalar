use super::equalisation::*;
use crate::fixed::*;

/// Signs of the samples in the long training symbols
const LTS_TIMES: [(bool,bool); 64] = [
  (0.15625    < 0.0, 0.0       < 0.0), (-0.0051213 < 0.0, -0.12033   < 0.0),
  (0.03975    < 0.0, -0.11116  < 0.0), (0.096832   < 0.0, 0.082798   < 0.0),
  (0.021112   < 0.0, 0.027886  < 0.0), (0.059824   < 0.0, -0.087707  < 0.0),
  (-0.11513   < 0.0, -0.05518  < 0.0), (-0.038316  < 0.0, -0.10617   < 0.0),
  (0.097541   < 0.0, -0.025888 < 0.0), (0.053338   < 0.0, 0.0040763  < 0.0),
  (0.00098898 < 0.0, -0.115    < 0.0), (-0.1368    < 0.0, -0.04738   < 0.0),
  (0.024476   < 0.0, -0.058532 < 0.0), (0.058669   < 0.0, -0.014939  < 0.0),
  (-0.022483  < 0.0, 0.16066   < 0.0), (0.11924    < 0.0, -0.0040956 < 0.0),
  (0.0625     < 0.0, -0.0625   < 0.0), (0.036918   < 0.0, 0.098344   < 0.0),
  (-0.057206  < 0.0, 0.039299  < 0.0), (-0.13126   < 0.0, 0.065227   < 0.0),
  (0.082218   < 0.0, 0.092357  < 0.0), (0.069557   < 0.0, 0.014122   < 0.0),
  (-0.06031   < 0.0, 0.081286  < 0.0), (-0.056455  < 0.0, -0.021804  < 0.0),
  (-0.035041  < 0.0, -0.15089  < 0.0), (-0.12189   < 0.0, -0.016566  < 0.0),
  (-0.12732   < 0.0, -0.020501 < 0.0), (0.075074   < 0.0, -0.07404   < 0.0),
  (-0.0028059 < 0.0, 0.053774  < 0.0), (-0.091888  < 0.0, 0.11513    < 0.0),
  (0.091717   < 0.0, 0.10587   < 0.0), (0.012285   < 0.0, 0.0976     < 0.0),
  (-0.15625   < 0.0, 0.0       < 0.0), (0.012285   < 0.0, -0.0976    < 0.0),
  (0.091717   < 0.0, -0.10587  < 0.0), (-0.091888  < 0.0, -0.11513   < 0.0),
  (-0.0028059 < 0.0, -0.053774 < 0.0), (0.075074   < 0.0, 0.07404    < 0.0),
  (-0.12732   < 0.0, 0.020501  < 0.0), (-0.12189   < 0.0, 0.016566   < 0.0),
  (-0.035041  < 0.0, 0.15089   < 0.0), (-0.056455  < 0.0, 0.021804   < 0.0),
  (-0.06031   < 0.0, -0.081286 < 0.0), (0.069557   < 0.0, -0.014122  < 0.0),
  (0.082218   < 0.0, -0.092357 < 0.0), (-0.13126   < 0.0, -0.065227  < 0.0),
  (-0.057206  < 0.0, -0.039299 < 0.0), (0.036918   < 0.0, -0.098344  < 0.0),
  (0.0625     < 0.0, 0.0625    < 0.0), (0.11924    < 0.0, 0.0040956  < 0.0),
  (-0.022483  < 0.0, -0.16066  < 0.0), (0.058669   < 0.0, 0.014939   < 0.0),
  (0.024476   < 0.0, 0.058532  < 0.0), (-0.1368    < 0.0, 0.04738    < 0.0),
  (0.00098898 < 0.0, 0.115     < 0.0), (0.053338   < 0.0, -0.0040763 < 0.0),
  (0.097541   < 0.0, 0.025888  < 0.0), (-0.038316  < 0.0, 0.10617    < 0.0),
  (-0.11513   < 0.0, 0.05518   < 0.0), (0.059824   < 0.0, 0.087707   < 0.0),
  (0.021112   < 0.0, -0.02788  < 0.0), (0.096832   < 0.0, -0.082798  < 0.0),
  (0.03975    < 0.0, 0.11116   < 0.0), (-0.0051213 < 0.0, 0.12033    < 0.0)
];

/// Perform the correlation between the input signal and the long training symbol, it is used after
/// the sort training symbol correlation to obtain a fine synchronisation.
///
/// To use it, we must add the new samples with the `push` methods, when the output score hit a
/// maximum, this means that the symbol was receivde during the 64 last samples.
///
/// ```rust
/// let mut lts_correlator = LtsCorrelator::new();
/// let best_index: usize = 0;
/// let best_score: i32 = -1;
///
/// for (i, sample) in samples.iter().enumerate() {
///     let score = lts_correlator.push(sample);
///
///     if score > best_score {
///         best_score = score
///         best_index = i;
///     }
/// }
///
/// println!("Long training symbol ended at sample number {}", best_index);
/// ```
pub struct LtsCorrelator {
    buffer: [complex32; 64],
}

impl LtsCorrelator {
    /// Create a new Long Training Symbol correlator
    pub fn new() -> Self {
        Self{
            buffer: [complex32::new(ZERO,ZERO); 64]
        }
    }

    fn process(&mut self, index: usize, acc: complex32, sample: complex32) {
        let lts_rel = LTS_TIMES[index].0;
        let lts_img = !LTS_TIMES[index].1;
        let rel = sample.i < ZERO;
        let img = sample.q < ZERO;

        let rr = if rel ^ lts_rel { -fixed32::from_raw(1) } else { fixed32::from_raw(1) };
        let ri = if rel ^ lts_img { -fixed32::from_raw(1) } else { fixed32::from_raw(1) };
        let ir = if img ^ lts_rel { -fixed32::from_raw(1) } else { fixed32::from_raw(1) };
        let ii = if img ^ lts_img { -fixed32::from_raw(1) } else { fixed32::from_raw(1) };

        self.buffer[index] = acc + complex32::new(rr-ii,ri+ir);
    }

    /// Return the correlation score between the long training symbol and `samples[t-64,t]`
    pub fn push(&mut self, sample: complex32) -> i32 {
        let score =
            self.buffer[63].i.raw() * self.buffer[63].i.raw() +
            self.buffer[63].q.raw() * self.buffer[63].q.raw();

        for i in (1..64).rev() {
            self.process(i, self.buffer[i-1], sample);
        }

        self.process(0, complex32::new(ZERO,ZERO), sample);
        return score;
    }
}

/// Perform the self-correlation of a stream of samples, assuming the input stream contains a
/// cyclic pattern repeated 10 times of period `16` (the parameters used in 802.11a).
pub struct StsCorrelator {
    accumulator_y: complex32,
    accumulator_z: fixed32,
    index_16: usize,
    index_144: usize,
    buffer_x_16: [complex32; 16],
    buffer_z_144: [fixed32; 144],
    buffer_y_144: [complex32; 144],
    last_sample: complex32,
}

impl StsCorrelator {
    pub fn new() -> Self {
        Self {
            accumulator_z: ZERO,
            last_sample: complex32::new(ZERO,ZERO),
            accumulator_y: complex32::new(ZERO,ZERO),
            buffer_x_16: [complex32::new(ZERO,ZERO); 16],
            buffer_y_144: [complex32::new(ZERO,ZERO); 144],
            buffer_z_144: [ZERO; 144],
            index_16: 0,
            index_144: 0,
        }
    }

    pub fn push(&mut self, sample: complex32) -> (fixed32, fixed32, complex32) {
        let x_t = self.last_sample;
        let x_tm16 = self.buffer_x_16[self.index_16];

        let y_tm144 = self.buffer_y_144[self.index_144];
        let y_t = x_t * x_tm16.conjugate();

        let z_tm144 = self.buffer_z_144[self.index_144];
        let z_t = (x_t * x_t.conjugate()).i;

        let accumulator_y = self.accumulator_y;
        let score1 = (self.accumulator_y * self.accumulator_y.conjugate()).i;
        let score2 = self.accumulator_z * self.accumulator_z;

        self.accumulator_y += y_t - y_tm144;
        self.accumulator_z += z_t - z_tm144;
        self.last_sample = sample;

        self.buffer_z_144[self.index_144] = z_t;
        self.buffer_y_144[self.index_144] = y_t;
        self.buffer_x_16[self.index_16] = x_t;

        self.index_16 += 1;
        self.index_144 += 1;
        if self.index_16 >= 16 { self.index_16 = 0; }
        if self.index_144 >= 144 { self.index_144 = 0; }

        // Avoid numeric instabilities with small values of the dividend
        let score = if score2 >= fixed32::from_raw(100) {score1 / score2} else {ZERO};
        return (score1, score, accumulator_y.conjugate());
    }
}

pub const BUFFER_SIZE: usize = 64;

pub const PEAK_BUFFER_SIZE: usize = 16;

#[derive(PartialEq, Eq)]
pub enum SynchronizerState {
    Idle,
    WaitLts,
    SecondLts,
    Symbol
}

pub struct Synchronizer {
    /// Long training symbol synchronisation
    lts_correlator: LtsCorrelator,

    /// Short training symbol synchronisation
    sts_correlator: StsCorrelator,

    /// Cyclic buffer of samples, used to remember the previous samples to return
    buffer: [complex32; BUFFER_SIZE],

    /// Index in the cyclic buffer
    buffer_index: usize,

    /// State of the synchronizer
    state: SynchronizerState,

    peak_detector: [fixed32; PEAK_BUFFER_SIZE],
    peak_detector_index: usize,

    time_since_last_symbol: usize,

    best_lts: i32,
    best_lts_time: usize,

    first_symbol: bool,

    time: usize,

    equalisation: Equalisation,
}

impl Synchronizer {
    pub fn new() -> Self {
        Self {
            peak_detector_index: 0,
            peak_detector: [ZERO; PEAK_BUFFER_SIZE],
            lts_correlator: LtsCorrelator::new(),
            sts_correlator: StsCorrelator::new(),
            buffer: [complex32::new(ZERO,ZERO); BUFFER_SIZE],
            equalisation: Equalisation::new(),
            state: SynchronizerState::Idle,
            time_since_last_symbol: 0,
            first_symbol: true,
            best_lts_time: 0,
            buffer_index: 0,
            best_lts: 0,
            time: 0,
        }
    }

    pub fn reset(&mut self) {
        let time = self.time;
        *self = Self::new();
        self.time = time;
    }

    pub fn push(&mut self, sample: complex32) -> Option<[complex32; 64]> {
        self.buffer[self.buffer_index] = sample;
        self.buffer_index = (self.buffer_index + 1) % BUFFER_SIZE;

        self.time += 1;

        if self.state == SynchronizerState::Idle {
            let (score, norm, _) = self.sts_correlator.push(sample);

            self.peak_detector[self.peak_detector_index] = score;
            self.peak_detector_index = (self.peak_detector_index + 1) % PEAK_BUFFER_SIZE;

            _ = self.lts_correlator.push(sample);

            //println!("{}" ,score);
            if norm >= fixed32::from(0.5) {
                // search for peak
                let mut found = true;
                let idx = (self.peak_detector_index + 8) % PEAK_BUFFER_SIZE;

                for i in 0..PEAK_BUFFER_SIZE {
                    if self.peak_detector[i] > self.peak_detector[idx] { found = false; }
                }

                if found {
                    self.state = SynchronizerState::WaitLts;
                    self.time_since_last_symbol = PEAK_BUFFER_SIZE - 8;
                    //println!("found peak at index: {}", self.time);
                }
            }

            return None;
        }

        self.time_since_last_symbol += 1;

        if self.state == SynchronizerState::WaitLts {
            let score = self.lts_correlator.push(sample);
            //println!("[{}] score: {}", self.time_since_last_symbol, score);

            if score > self.best_lts {
                self.best_lts_time = self.time_since_last_symbol;
                self.best_lts = score;
            }

            // Decide Lts end timing
            if self.time_since_last_symbol == 81 + PEAK_BUFFER_SIZE {
                self.time_since_last_symbol -= self.best_lts_time;
                self.state = SynchronizerState::SecondLts;
                return None;
            }

            return None;
        }

        //let score = self.lts_correlator.push(sample);
        //println!("[{}] score: {}", self.time_since_last_symbol, score);

        if self.time_since_last_symbol == 81 {
            self.time_since_last_symbol = 0;

            let mut out = [complex32::new(ZERO,ZERO); 64];
            for i in 0..64 {
                out[i] = self.buffer[(self.buffer_index+i) % BUFFER_SIZE];
            }

            if self.state == SynchronizerState::SecondLts {
                self.state = SynchronizerState::Symbol;
                self.equalisation.set_ltf(&out);
                self.first_symbol = true;
                return None;
            }

            let mut fft = super::fft::fft64(&out, false);
            self.equalisation.run(self.first_symbol, &mut fft);
            self.first_symbol = false;
            println!("symbol: ");
            for i in 0..64 {
                println!("{} rel: {}\timg: {}", i, fft[i].i, fft[i].q);
            }
            return Some(fft);
        }

        return None;
    }
}
