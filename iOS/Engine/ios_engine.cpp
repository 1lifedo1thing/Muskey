#include "ios_engine.h"

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <thread>
#include <vector>

#include "rubberband/RubberBandStretcher.h"

using RubberBand::RubberBandStretcher;

namespace {

constexpr size_t maxChunk = 4096;
// Fed to a voice at its start, allocated before any audio thread runs.
static const std::vector<float> padZeros(maxChunk, 0.0f);
// The render splits its buffer into parts of this size, so that a jump, a loop end or the end of the song lands within
// a few milliseconds of where it belongs, and the place that plays is known that closely.
constexpr size_t partFrames = 256;

// Rubber Band's R3 engine in real-time mode, as Muskey's pitch change runs it on the Mac.
constexpr RubberBandStretcher::Options realTimeOptions =
    RubberBandStretcher::OptionProcessRealTime | RubberBandStretcher::OptionEngineFiner;

// A stereo FIFO of interleaved frames, used on one thread only.
struct Fifo {
    std::vector<float> data;
    size_t capacity;
    uint64_t written = 0, read = 0;

    explicit Fifo(size_t frames) : data(frames * 2), capacity(frames) {}

    size_t fill() const { return size_t(written - read); }

    void write(const float *left, const float *right, size_t frames) {
        size_t n = std::min(frames, capacity - fill());
        for (size_t i = 0; i < n; i++) {
            size_t index = size_t((written + i) % capacity) * 2;
            data[index] = left[i];
            data[index + 1] = right[i];
        }
        written += n;
    }

    void readInto(float *left, float *right, size_t frames) {
        for (size_t i = 0; i < frames; i++) {
            size_t index = size_t((read + i) % capacity) * 2;
            left[i] = data[index];
            right[i] = data[index + 1];
        }
        read += frames;
    }
};

// The look-ahead peak limiter of the Mac's pitch change: shifting a song can raise its peaks, so one mastered near full
// scale would clip. The signal is delayed by the look-ahead and the gain falls that much before a peak.
struct Limiter {
    static constexpr float ceiling = 0.891f; // −1 dBFS
    size_t lookahead;
    std::vector<float> delayed;
    std::vector<float> required;
    std::vector<float> released;
    double releasedSum;
    size_t position = 0;
    float gain = 1;
    float releaseStep;

    explicit Limiter(double rate)
        : lookahead(size_t(rate * 0.002)), delayed(lookahead * 2), required(lookahead + 1, 1.0f),
          released(lookahead, 1.0f), releasedSum(double(lookahead)),
          releaseStep(float(1 - std::exp(-1 / (rate * 0.15)))) {}

    void process(float *left, float *right, size_t frames) {
        for (size_t f = 0; f < frames; f++) {
            float peak = std::max(std::abs(left[f]), std::abs(right[f]));
            required[position % required.size()] = peak > ceiling ? ceiling / peak : 1.0f;
            float held = 1.0f;
            for (float g : required) held = std::min(held, g);
            gain = held < gain ? held : gain + (held - gain) * releaseStep;
            size_t slot = position % lookahead;
            releasedSum += gain - released[slot];
            released[slot] = gain;
            float applied = float(releasedSum / double(lookahead));
            float outL = delayed[slot * 2] * applied, outR = delayed[slot * 2 + 1] * applied;
            delayed[slot * 2] = left[f];
            delayed[slot * 2 + 1] = right[f];
            left[f] = outL;
            right[f] = outR;
            position++;
        }
    }
};

// One Rubber Band stretcher and the shifted audio that it handed back, waiting to be played. `key` is the shift that
// the voice was started for; `pitch` is what it applies, the key plus the tempo correction, which follows the speed
// continuously instead of starting another voice.
struct Voice {
    RubberBandStretcher stretcher;
    Fifo output;
    float key = 0, pitch = 0;
    uint64_t start = 0;
    bool priming = true;
    // Zeros fed ahead of `start`, and the output that they make, which is dropped as it comes.
    size_t padded = 0, dropping = 0;
    uint64_t dropped = 0;

    explicit Voice(double rate) : stretcher(size_t(rate), 2, realTimeOptions), output(size_t(rate) * 2) {
        stretcher.setMaxProcessSize(maxChunk);
    }

    void setPitch(float value) {
        stretcher.setPitchScale(std::pow(2.0, value / 12.0));
        pitch = value;
    }

    // Without the start pad, Rubber Band windows away the first few thousand frames of what it is fed, the start of
    // every song. With it, the output lines up with the input after the start delay.
    void restart(float newKey, float correction, uint64_t at, float *const *scratch) {
        stretcher.reset();
        key = newKey;
        setPitch(newKey + correction);
        output.written = output.read = 0;
        start = at;
        priming = true;
        padded = stretcher.getPreferredStartPad();
        dropping = stretcher.getStartDelay();
        dropped = 0;
        const float *silence[2] = {padZeros.data(), padZeros.data()};
        for (size_t left = padded; left > 0;) {
            size_t m = std::min(left, maxChunk);
            stretcher.process(silence, m, false);
            drain(scratch);
            left -= m;
        }
    }

    void feed(const float *const *input, size_t n, float *const *scratch) {
        stretcher.process(input, n, false);
        drain(scratch);
    }

    void drain(float *const *scratch) {
        for (int guard = 0; guard < 64; guard++) {
            int available = stretcher.available();
            if (available <= 0) break;
            size_t got = stretcher.retrieve(scratch, std::min(size_t(available), maxChunk));
            if (got == 0) break;
            size_t skip = std::min(got, dropping);
            dropping -= skip;
            dropped += skip;
            if (got > skip) output.write(scratch[0] + skip, scratch[1] + skip, got - skip);
        }
    }

    // The input frame that the next frame played was made from. The output runs behind the input by the start delay
    // less the start pad, plus the zeros fed at the start; the delay and the pad change with the pitch.
    int64_t playing() {
        int64_t lag = int64_t(stretcher.getStartDelay()) - int64_t(stretcher.getPreferredStartPad()) + int64_t(padded);
        return int64_t(start) + int64_t(output.read + dropped) - lag;
    }

    bool play(float *left, float *right, size_t n, size_t cushion) {
        size_t fill = output.fill();
        if (priming && fill >= cushion + n) priming = false;
        size_t got = priming ? 0 : std::min(n, fill);
        output.readInto(left, right, got);
        std::fill(left + got, left + n, 0.0f);
        std::fill(right + got, right + n, 0.0f);
        if (priming || got == n) return true;
        priming = true;
        return false;
    }
};

// The voices' input as it went in, played in place of a voice at the original key and normal speed, where Rubber Band
// would change nothing at the cost of a core. It is read as far behind as the voice it replaces ran.
struct DryLine {
    std::vector<float> data;
    size_t capacity, mask;

    static size_t roundUp(size_t frames) {
        size_t capacity = 1;
        while (capacity < frames) capacity <<= 1;
        return capacity;
    }

    explicit DryLine(size_t frames) : data(roundUp(frames) * 2), capacity(roundUp(frames)), mask(roundUp(frames) - 1) {}

    void write(uint64_t at, const float *left, const float *right, size_t frames) {
        for (size_t i = 0; i < frames; i++) {
            size_t index = size_t((at + i) & mask) * 2;
            data[index] = left[i];
            data[index + 1] = right[i];
        }
    }

    void read(uint64_t at, float *left, float *right, size_t frames) const {
        for (size_t i = 0; i < frames; i++) {
            size_t index = size_t((at + i) & mask) * 2;
            left[i] = data[index];
            right[i] = data[index + 1];
        }
    }
};

// A Kaiser-windowed sinc for reading the song between its samples. Read faster than its rate, the cutoff falls with
// the speed so the song doesn't alias, and the kernel grows to keep the same slope.
struct Kernel {
    static constexpr int phases = 256;
    int half = 16, taps = 32;
    std::vector<float> table;

    explicit Kernel(double topSpeed) {
        double scale = std::min(1.0, 1.0 / topSpeed);
        half = int(std::ceil(16 / scale));
        taps = half * 2;
        table.assign(size_t(phases + 1) * size_t(taps), 0.0f);
        double cutoff = 0.97 * scale, beta = 8.0;
        auto bessel = [](double x) {
            double sum = 1, term = 1;
            for (int k = 1; k < 30; k++) {
                term *= (x / (2 * k)) * (x / (2 * k));
                sum += term;
            }
            return sum;
        };
        for (int p = 0; p <= phases; p++) {
            double f = double(p) / phases;
            for (int t = 0; t < taps; t++) {
                double x = double(t - half + 1) - f;
                double sinc = std::abs(x) < 1e-9 ? cutoff : std::sin(M_PI * cutoff * x) / (M_PI * x);
                double w = std::abs(x) >= half ? 0 : bessel(beta * std::sqrt(1 - (x / half) * (x / half))) / bessel(beta);
                table[size_t(p) * taps + t] = float(sinc * w);
            }
        }
        if (scale >= 1) {
            // At phase 0 the read lands on a frame, which comes out unchanged.
            for (int t = 0; t < taps; t++) table[size_t(t)] = t == half - 1 ? 1.0f : 0.0f;
            for (int t = 0; t < taps; t++) table[size_t(phases) * taps + t] = t == half ? 1.0f : 0.0f;
        }
    }
};

constexpr int stemCount = ME_STEMS;

} // namespace

struct MESong {
    float *left = nullptr, *right = nullptr;
    uint64_t capacity;
    std::atomic<uint64_t> decoded{0};
    std::atomic<uint64_t> length;
    std::atomic<bool> finished{false};

    explicit MESong(uint64_t frames) : capacity(frames), length(frames) {
        // calloc hands out pages that are only made real when the decoder writes them.
        left = static_cast<float *>(calloc(size_t(frames) + 8, sizeof(float)));
        right = static_cast<float *>(calloc(size_t(frames) + 8, sizeof(float)));
    }

    ~MESong() {
        free(left);
        free(right);
    }
};

MESong *me_song_create(uint64_t capacity) { return new MESong(capacity); }
float *me_song_left(MESong *song) { return song->left; }
float *me_song_right(MESong *song) { return song->right; }
void me_song_set_decoded(MESong *song, uint64_t frames) {
    song->decoded.store(std::min(frames, song->capacity), std::memory_order_release);
}
void me_song_finish(MESong *song, uint64_t frames) {
    frames = std::min(frames, song->capacity);
    song->length.store(frames, std::memory_order_relaxed);
    song->decoded.store(frames, std::memory_order_release);
    song->finished.store(true, std::memory_order_release);
}
uint64_t me_song_decoded(const MESong *song) { return song->decoded.load(std::memory_order_acquire); }
uint64_t me_song_length(const MESong *song) { return song->length.load(std::memory_order_acquire); }
int me_song_finished(const MESong *song) { return song->finished.load(std::memory_order_acquire) ? 1 : 0; }
void me_song_destroy(MESong *song) { delete song; }

struct MEStems {
    static constexpr int blockShift = 12;
    const int16_t *planes;
    uint64_t frames;
    float scale;
    size_t blocks;
    std::unique_ptr<std::atomic<uint8_t>[]> ready;
    std::atomic<uint64_t> readyCount{0};

    MEStems(const int16_t *planes, uint64_t frames, float scale)
        : planes(planes), frames(frames), scale(scale), blocks(size_t((frames + (1u << blockShift) - 1) >> blockShift)),
          ready(new std::atomic<uint8_t>[std::max<size_t>(1, blocks)]) {
        for (size_t b = 0; b < std::max<size_t>(1, blocks); b++) ready[b].store(0, std::memory_order_relaxed);
    }

    bool blockReady(uint64_t frame) const {
        size_t block = size_t(frame >> blockShift);
        return block < blocks && ready[block].load(std::memory_order_acquire) != 0;
    }

    const int16_t *plane(int p) const { return planes + size_t(p) * size_t(frames); }
};

MEStems *me_stems_create(const int16_t *planes, uint64_t frames, float scale) { return new MEStems(planes, frames, scale); }

void me_stems_mark(MEStems *stems, uint64_t from, uint64_t to) {
    to = std::min(to, stems->frames);
    if (to <= from) return;
    constexpr uint64_t size = uint64_t(1) << MEStems::blockShift;
    uint64_t first = (from + size - 1) >> MEStems::blockShift;
    // The last block of the song is shorter than the others, and counts once the song's end is written.
    uint64_t last = to == stems->frames ? (to + size - 1) >> MEStems::blockShift : to >> MEStems::blockShift;
    for (uint64_t b = first; b < last && b < stems->blocks; b++) {
        if (stems->ready[b].exchange(1, std::memory_order_acq_rel) == 0) stems->readyCount.fetch_add(1, std::memory_order_relaxed);
    }
}

void me_stems_mark_all(MEStems *stems) { me_stems_mark(stems, 0, stems->frames); }

int me_stems_ready(const MEStems *stems, uint64_t from, uint64_t to) {
    to = std::min(to, stems->frames);
    for (uint64_t b = from >> MEStems::blockShift; b < stems->blocks && (b << MEStems::blockShift) < to; b++) {
        if (stems->ready[b].load(std::memory_order_acquire) == 0) return 0;
    }
    return 1;
}

uint64_t me_stems_first_missing(const MEStems *stems, uint64_t from) {
    for (uint64_t b = from >> MEStems::blockShift; b < stems->blocks; b++) {
        if (stems->ready[b].load(std::memory_order_acquire) == 0) return std::max(from, b << MEStems::blockShift);
    }
    return stems->frames;
}

uint64_t me_stems_next_ready(const MEStems *stems, uint64_t from) {
    for (uint64_t b = from >> MEStems::blockShift; b < stems->blocks; b++) {
        if (stems->ready[b].load(std::memory_order_acquire) != 0) return std::max(from, b << MEStems::blockShift);
    }
    return stems->frames;
}

double me_stems_progress(const MEStems *stems) {
    return stems->blocks == 0 ? 1 : double(stems->readyCount.load(std::memory_order_relaxed)) / double(stems->blocks);
}

uint64_t me_stems_frames(const MEStems *stems) { return stems->frames; }
uint32_t me_stems_block_frames(void) { return 1u << MEStems::blockShift; }
void me_stems_destroy(MEStems *stems) { delete stems; }

struct MEEngine {
    double rate;

    // MARK: Commands, written by other threads and taken at the start of each render.
    std::atomic<MESong *> nextSong{nullptr};
    std::atomic<double> nextStart{0};
    // 1 loads the song, 2 the stream, 3 switches from the stream to the song, 4 unloads.
    std::atomic<int> nextKind{0};
    std::atomic<uint32_t> loadsAsked{0};
    uint32_t loadsTaken = 0;
    /// The seeks asked before the last load, which belong to the song that it replaced.
    std::atomic<uint32_t> nextSeeks{0};
    std::atomic<MEStems *> nextStems{nullptr};
    std::atomic<uint32_t> stemsAsked{0};
    uint32_t stemsTaken = 0;
    std::atomic<bool> playWanted{false};
    std::atomic<double> seekTarget{0};
    std::atomic<uint32_t> seeksAsked{0};
    uint32_t seeksTaken = 0;
    std::atomic<double> rewindTarget{0};
    std::atomic<uint32_t> rewindsAsked{0};
    uint32_t rewindsTaken = 0;
    std::atomic<double> loopStart{0}, loopEnd{0};
    std::atomic<float> semitones{0};
    std::atomic<double> speed{1};
    std::atomic<bool> stemsWanted{false};
    std::atomic<float> stemVolume[stemCount];
    std::atomic<float> stemLevel[stemCount];

    // Rendering: set while a render runs, and counted after each, for me_quiesce.
    std::atomic<bool> rendering{false};
    std::atomic<uint64_t> renders{0};

    // MARK: Published state.
    std::atomic<double> outPosition{0};
    std::atomic<double> outRate{0};
    std::atomic<uint64_t> outHostTime{0};
    std::atomic<bool> outPlaying{false}, outStreaming{false}, outWaiting{false}, outStemsPlaying{false}, outAwaiting{false},
        outArrived{false};
    std::atomic<double> outAwaitedFrame{0};
    std::atomic<uint32_t> ends{0}, spins{0}, seeksDone{0};
    std::atomic<uint64_t> underruns{0};
    std::atomic<uint64_t> outHostFrame{0};

    // MARK: The output meter, for the waveform's motion.
    // The output is heard later than it is rendered, by the output's latency (a few milliseconds from the speaker,
    // about a quarter of a second over Bluetooth), so each part's meter is kept with the output frame it ends at, and
    // the waveform reads the one that is heard. 512 parts of 256 frames hold about three seconds.
    struct MeterEntry {
        std::atomic<uint64_t> frame{0};
        std::atomic<float> level{0}, pulse{0};
    };
    static constexpr size_t meterCount = 512;
    std::array<MeterEntry, meterCount> meters;
    std::atomic<uint64_t> metersWritten{0};
    uint64_t outFrames = 0;
    float meterPower = 0, meterLevel = 0, meterAverage = 0, meterPulse = 0;

    // MARK: The audio thread's own state.
    MESong *song = nullptr;
    MEStems *stems = nullptr;
    enum class Source { none, song, stream } source = Source::none;
    // Switching from the stream to the song: the song runs unheard until it plays the stream's moment.
    bool switching = false;
    size_t switchFrames = 0, switchSettle = 0, switchWait = 0;
    // The song frame less the stream frame of the same sound, found by matching what the stream played in the song.
    double switchOffset = 0;
    float streamMix = 0; // 1 plays the stream, 0 the song
    bool playing = false, running = false;
    float playGain = 0;
    double position = 0; // the song frame that the reader is at
    bool waiting = false;
    // The end of the song was fed at input frame endFed, and plays once the output gets there.
    bool endFeeding = false;
    uint64_t endFed = 0;

    // A move of the read position: the input fades out, jumps, and fades back in.
    enum class Jump { none, out, in } jump = Jump::none;
    double jumpTo = 0;
    size_t jumpLeft = 0, jumpFrames;
    bool jumpIsSeek = false;
    uint32_t seekOfJump = 0;
    size_t loopFadeFrames;

    // The backspin: the song heard last plays backwards from spinAt, and the song from `position` comes in under the
    // last quarter of it.
    size_t spinLeft = 0, spinTotal;
    double spinAt = 0;
    float spinLowLeft = 0, spinLowRight = 0;

    // The song mixed with its stems, frames [timelineFrom, timelineTo) of the song, which the reader reads between.
    static constexpr size_t timelineSize = size_t(1) << 16;
    std::vector<float> timelineLeft, timelineRight;
    int64_t timelineFrom = 0, timelineTo = 0;
    float stemsMix = 0;
    float stemVolumeNow[stemCount];
    double stemEnergy[stemCount];
    size_t stemFrames = 0;
    // The first stems of the song: the moment heard when they were asked for, which the output steps back to.
    bool stemsArmed = true, stemsAwaiting = false;
    /// The stems of the moment asked for are there, while the singing goes on until the app moves the song back to it.
    bool stemsArrived = false;
    double stemsAskedAt = 0;

    // The reader's kernels: index 0 for speeds up to 1, then one per 0.05 up to 1.5.
    std::vector<std::unique_ptr<Kernel>> kernels;
    std::vector<float> weights;

    // The voices.
    Voice voices[2];
    int active = 0;
    enum class Phase { steady, warming, fading } phase = Phase::steady;
    uint64_t fed = 0, warmed = 0;
    size_t faded = 0, fadeFrames, maxWarmFrames, cushionFrames;
    DryLine dry;
    bool bypass = false, toDry = false;
    uint64_t dryAt = 0;
    float *scratchFrames[2] = {nullptr, nullptr};
    size_t dryFadeFrames;
    Limiter limiter;

    // Where each part of the input came from in the song: input frame `fed`, song frame `position`, moving `step` song
    // frames for each input frame. The place that plays is looked up from the input frame that the output plays.
    struct Mark {
        uint64_t fed;
        double position, step;
    };
    static constexpr size_t markCount = 2048;
    std::array<Mark, markCount> marks{};
    uint64_t markWritten = 0;

    // The stream: a ring of stereo frames, written by the stream reader and read here.
    static constexpr size_t streamCapacity = size_t(1) << 18;
    std::vector<float> streamLeft, streamRight;
    std::atomic<uint64_t> streamWritten{0}, streamRead{0};
    std::atomic<double> streamPositionOut{0};
    std::atomic<double> streamClockSpeed{1};
    double streamPosition = 0;
    bool streamPriming = true;
    float streamGain = 0;
    size_t streamTarget, streamMost;

    std::vector<float> inLeft, inRight, outLeft, outRight, nextLeft, nextRight, streamOutLeft, streamOutRight, timeline2Left,
        timeline2Right;

    explicit MEEngine(double rate)
        : rate(rate), jumpFrames(size_t(rate * 0.008)), loopFadeFrames(size_t(rate * 0.003)), spinTotal(size_t(rate * 0.9)),
          timelineLeft(timelineSize), timelineRight(timelineSize), voices{Voice(rate), Voice(rate)},
          fadeFrames(size_t(rate * 0.2)), maxWarmFrames(size_t(rate * 0.5)), cushionFrames(size_t(rate * 0.01)),
          dry(size_t(rate * 2.5) + maxChunk), dryFadeFrames(size_t(rate * 0.02)), limiter(rate),
          streamLeft(streamCapacity), streamRight(streamCapacity), streamTarget(size_t(rate * 0.25)),
          streamMost(size_t(rate * 1.0)), inLeft(maxChunk), inRight(maxChunk), outLeft(maxChunk), outRight(maxChunk),
          nextLeft(maxChunk), nextRight(maxChunk), streamOutLeft(maxChunk), streamOutRight(maxChunk),
          timeline2Left(maxChunk), timeline2Right(maxChunk) {
        for (int i = 0; i < stemCount; i++) {
            stemVolume[i].store(1.0f);
            stemLevel[i].store(0.0f);
            stemVolumeNow[i] = 1.0f;
            stemEnergy[i] = 0;
        }
        kernels.push_back(std::make_unique<Kernel>(1.0));
        for (int k = 1; k <= 10; k++) kernels.push_back(std::make_unique<Kernel>(1.0 + 0.05 * k));
        size_t most = 0;
        for (auto &k : kernels) most = std::max(most, size_t(k->taps));
        weights.assign(most, 0.0f);
    }

    const Kernel &kernel(double step) const {
        if (step <= 1.0) return *kernels[0];
        int k = std::clamp(int(std::ceil((step - 1.0) / 0.05 - 1e-9)), 1, 10);
        return *kernels[size_t(k)];
    }

    float correction() const {
        double s = std::clamp(speed.load(std::memory_order_relaxed), 0.25, 4.0);
        float c = float(-12.0 * std::log2(s));
        return std::abs(c) < 1e-4f ? 0.0f : c;
    }

    // MARK: Song frames

    uint64_t songDecoded() const { return song ? song->decoded.load(std::memory_order_acquire) : 0; }
    bool songFinished() const { return song && song->finished.load(std::memory_order_acquire); }
    uint64_t songLength() const { return song ? song->length.load(std::memory_order_acquire) : 0; }

    // MARK: The timeline: the song with its stems

    void resetTimeline(double at) {
        int64_t first = int64_t(std::floor(at)) - 64;
        timelineFrom = timelineTo = first;
    }

    void settleStems() {
        for (int i = 0; i < stemCount; i++) stemVolumeNow[i] = stemVolume[i].load(std::memory_order_relaxed);
    }

    // Computes the timeline up to song frame `upTo`, each frame once, with the stems' volumes and the crossfade
    // between the song and the stems gliding frame by frame.
    void extendTimeline(int64_t upTo) {
        if (upTo <= timelineTo) return;
        if (upTo - timelineTo > int64_t(timelineSize) / 2) timelineFrom = timelineTo = upTo - int64_t(timelineSize) / 2;
        const float *sl = song ? song->left : nullptr, *sr = song ? song->right : nullptr;
        int64_t decoded = int64_t(songDecoded());
        bool wanted = stemsWanted.load(std::memory_order_relaxed);
        const MEStems *st = stems;
        const float mixStep = float(1.0 / (0.03 * rate));
        const float glide = float(1.0 - std::exp(-1.0 / (0.015 * rate)));
        float targets[stemCount];
        for (int i = 0; i < stemCount; i++) targets[i] = stemVolume[i].load(std::memory_order_relaxed);
        const int16_t *planes[stemCount * 2] = {};
        if (st) for (int p = 0; p < stemCount * 2; p++) planes[p] = st->plane(p);
        int64_t cachedBlock = -1;
        bool cachedReady = false;
        for (int64_t j = timelineTo; j < upTo; j++) {
            float l = 0, r = 0;
            if (sl && j >= 0 && j < decoded) {
                l = sl[j];
                r = sr[j];
            }
            if (st) {
                bool ready = false;
                if (j >= 0 && uint64_t(j) < st->frames) {
                    int64_t block = j >> MEStems::blockShift;
                    if (block != cachedBlock) {
                        cachedBlock = block;
                        cachedReady = st->blockReady(uint64_t(j));
                    }
                    ready = cachedReady;
                }
                float target = wanted && ready && !stemsAwaiting ? 1.0f : 0.0f;
                stemsMix += std::clamp(target - stemsMix, -mixStep, mixStep);
                float stemL = 0, stemR = 0;
                // The meters show every stem that is separated here, mixed in or not.
                for (int i = 0; i < stemCount; i++) {
                    stemVolumeNow[i] += (targets[i] - stemVolumeNow[i]) * glide;
                    if (!ready) continue;
                    float a = float(planes[i * 2][j]) * st->scale, b = float(planes[i * 2 + 1][j]) * st->scale;
                    stemEnergy[i] += double(a * a + b * b);
                    stemL += a * stemVolumeNow[i];
                    stemR += b * stemVolumeNow[i];
                }
                if (ready) stemFrames++;
                if (stemsMix > 0) {
                    l = l * (1 - stemsMix) + stemL * stemsMix;
                    r = r * (1 - stemsMix) + stemR * stemsMix;
                }
            }
            size_t index = size_t(j) & (timelineSize - 1);
            timelineLeft[index] = l;
            timelineRight[index] = r;
        }
        timelineTo = upTo;
        if (timelineTo - timelineFrom > int64_t(timelineSize) - 8) timelineFrom = timelineTo - int64_t(timelineSize) + 8;
    }

    void publishLevels() {
        for (int i = 0; i < stemCount; i++) {
            float rms = stemFrames > 0 ? float(std::sqrt(stemEnergy[i] / double(2 * stemFrames))) : 0.0f;
            float last = stemLevel[i].load(std::memory_order_relaxed);
            stemLevel[i].store(rms > last ? rms : last * 0.9f + rms * 0.1f, std::memory_order_relaxed);
            stemEnergy[i] = 0;
        }
        stemFrames = 0;
    }

    // Reads `n` frames of the timeline from song frame `from`, `step` apart, into left and right.
    void readTimeline(double from, double step, size_t n, float *left, float *right) {
        const Kernel &k = kernel(step);
        int64_t last = int64_t(std::floor(from + double(n - 1) * step)) + k.half + 1;
        extendTimeline(last + 1);
        const float *tl = timelineLeft.data(), *tr = timelineRight.data();
        constexpr size_t mask = timelineSize - 1;
        if (step == 1.0 && from == std::floor(from)) {
            int64_t first = int64_t(from);
            for (size_t i = 0; i < n; i++) {
                size_t index = size_t(first + int64_t(i)) & mask;
                left[i] = tl[index];
                right[i] = tr[index];
            }
            return;
        }
        float *w = weights.data();
        const int taps = k.taps;
        for (size_t i = 0; i < n; i++) {
            double x = from + double(i) * step;
            double whole = std::floor(x);
            double scaled = (x - whole) * Kernel::phases;
            int p = std::min(Kernel::phases - 1, int(scaled));
            float mixPhase = float(scaled - p);
            const float *k0 = &k.table[size_t(p) * taps], *k1 = k0 + taps;
            for (int t = 0; t < taps; t++) w[t] = k0[t] + (k1[t] - k0[t]) * mixPhase;
            int64_t first = int64_t(whole) + 1 - k.half;
            float sl = 0, sr = 0;
            for (int t = 0; t < taps; t++) {
                size_t index = size_t(first + t) & mask;
                sl += tl[index] * w[t];
                sr += tr[index] * w[t];
            }
            left[i] = sl;
            right[i] = sr;
        }
    }

    void mark(uint64_t at, double from, double step) {
        Mark &m = marks[markWritten % markCount];
        m.fed = at;
        m.position = from;
        m.step = step;
        markWritten++;
    }

    // The song frame that input frame `frame` was made from.
    double positionOf(int64_t frame) const {
        if (markWritten == 0) return position;
        uint64_t oldest = markWritten > markCount ? markWritten - markCount : 0;
        for (uint64_t i = markWritten; i > oldest; i--) {
            const Mark &m = marks[(i - 1) % markCount];
            if (frame >= int64_t(m.fed)) return m.position + double(frame - int64_t(m.fed)) * m.step;
        }
        const Mark &m = marks[oldest % markCount];
        return m.position;
    }

    // MARK: The input of the voices

    // Fills inLeft/inRight with `n` frames of the song from where the reader is, through jumps, loop ends and the end
    // of the song, and marks where each part came from.
    void readInput(size_t n) {
        double step = std::clamp(speed.load(std::memory_order_relaxed), 0.5, 1.5);
        double ls = loopStart.load(std::memory_order_relaxed), le = loopEnd.load(std::memory_order_relaxed);
        bool looping = le > ls + rate * 0.05;
        uint64_t decoded = songDecoded();
        bool finished = songFinished();
        double length = double(songLength());
        size_t i = 0;
        waiting = false;
        while (i < n) {
            size_t m = n - i;
            // A loop end passed a moment ago, as when the loop is set just behind the place that plays.
            if (jump == Jump::none && looping && position >= le && position < le + rate * 0.5) {
                jump = Jump::out;
                jumpLeft = loopFadeFrames;
                jumpTo = ls;
                jumpIsSeek = false;
            }
            if (jump == Jump::none && looping && position < le) {
                double fadeStart = le - double(loopFadeFrames) * step;
                if (position >= fadeStart) {
                    jump = Jump::out;
                    jumpLeft = loopFadeFrames;
                    jumpTo = ls + std::max(0.0, position + double(loopFadeFrames) * step - le);
                    jumpIsSeek = false;
                } else {
                    m = std::min(m, size_t(std::ceil((fadeStart - position) / step)));
                }
            }
            if (jump != Jump::none) m = std::min(m, jumpLeft);
            m = std::max<size_t>(1, m);
            // The end of the song.
            if (finished && position >= length) {
                std::fill(inLeft.begin() + long(i), inLeft.begin() + long(n), 0.0f);
                std::fill(inRight.begin() + long(i), inRight.begin() + long(n), 0.0f);
                mark(fed + i, length, 0);
                if (!endFeeding) {
                    endFeeding = true;
                    endFed = fed + i;
                }
                return;
            }
            // The decoder hasn't reached the frames that the read needs yet.
            int64_t needed = int64_t(std::floor(position + double(m - 1) * step)) + kernel(step).half + 2;
            if (!finished && needed > int64_t(decoded)) {
                waiting = true;
                std::fill(inLeft.begin() + long(i), inLeft.begin() + long(n), 0.0f);
                std::fill(inRight.begin() + long(i), inRight.begin() + long(n), 0.0f);
                mark(fed + i, position, 0);
                return;
            }
            mark(fed + i, position, step);
            readTimeline(position, step, m, inLeft.data() + i, inRight.data() + i);
            if (jump != Jump::none) {
                size_t total = jumpIsSeek ? jumpFrames : loopFadeFrames;
                for (size_t f = 0; f < m; f++) {
                    float x = float(jumpLeft - f) / float(total);
                    float gain = jump == Jump::out ? x : 1 - x;
                    inLeft[i + f] *= gain;
                    inRight[i + f] *= gain;
                }
                jumpLeft -= m;
            }
            position += double(m) * step;
            i += m;
            if (jump != Jump::none && jumpLeft == 0) {
                if (jump == Jump::out) {
                    position = std::max(0.0, jumpTo);
                    resetTimeline(position);
                    endFeeding = false;
                    jump = Jump::in;
                    jumpLeft = jumpIsSeek ? jumpFrames : loopFadeFrames;
                } else {
                    jump = Jump::none;
                    if (jumpIsSeek) seeksDone.store(seekOfJump, std::memory_order_release);
                }
            }
        }
    }

    void startSpin(double target) {
        spinTotal = spinLeft = size_t(rate * 0.9);
        spinAt = position - 2;
        spinLowLeft = spinLowRight = 0;
        position = std::max(0.0, target);
        resetTimeline(position);
        jump = Jump::none;
        endFeeding = false;
        spins.fetch_add(1, std::memory_order_relaxed);
    }

    // Plays the backspin into the input: up to six times the speed within its first tenth, then slowing to a stop,
    // with a low-pass that follows the speed, and the song from its new place coming in under its last quarter.
    void renderSpin(size_t n) {
        const float *sl = song->left, *sr = song->right;
        double decoded = double(songDecoded());
        double total = double(spinTotal);
        constexpr double top = 6;
        size_t quarter = spinTotal / 4;
        // The timeline plays under the last quarter of the spin, and on after it.
        size_t timelineFirst = std::min(n, spinLeft > quarter ? spinLeft - quarter : 0);
        double timelineFrom = position, step = std::clamp(speed.load(std::memory_order_relaxed), 0.5, 1.5);
        if (timelineFirst < n) {
            readTimeline(position, step, n - timelineFirst, timeline2Left.data(), timeline2Right.data());
            position += double(n - timelineFirst) * step;
        }
        double spinFrom = spinAt;
        size_t spun = 0;
        for (size_t f = 0; f < n; f++) {
            float tl = f >= timelineFirst ? timeline2Left[f - timelineFirst] : 0.0f;
            float tr = f >= timelineFirst ? timeline2Right[f - timelineFirst] : 0.0f;
            if (spinLeft == 0) {
                inLeft[f] = tl;
                inRight[f] = tr;
                continue;
            }
            double x = 1 - double(spinLeft) / total;
            double speedNow = x < 0.1 ? top * std::sin(M_PI / 2 * x / 0.1) : top * std::pow(1 - (x - 0.1) / 0.9, 1.7);
            spinAt = std::max(0.0, spinAt - speedNow);
            uint64_t i = uint64_t(spinAt);
            float frac = float(spinAt - double(i));
            float l = 0, r = 0;
            if (double(i + 1) < decoded) {
                l = sl[i] * (1 - frac) + sl[i + 1] * frac;
                r = sr[i] * (1 - frac) + sr[i + 1] * frac;
            }
            float cut = float(std::min(1.0, 2 * M_PI * 6000 / std::max(1.0, speedNow) / rate));
            spinLowLeft += cut * (l - spinLowLeft);
            spinLowRight += cut * (r - spinLowRight);
            double t = x > 0.75 ? (x - 0.75) / 0.25 : 0;
            float gain = float(std::min(1.0, x / 0.02) * std::cos(M_PI / 2 * t));
            float in = float(std::sin(M_PI / 2 * t));
            inLeft[f] = spinLowLeft * gain + tl * in;
            inRight[f] = spinLowRight * gain + tr * in;
            spinLeft--;
            spun++;
        }
        // The spin's part is marked as where it passed, so the time runs back with it, then the timeline's part.
        if (timelineFirst > 0) mark(fed, spinFrom, (spinAt - spinFrom) / double(std::max<size_t>(1, std::min(spun, timelineFirst))));
        if (timelineFirst < n) mark(fed + timelineFirst, timelineFrom, step);
    }

    // MARK: The voices

    float playingKey() const { return bypass ? 0.0f : voices[active].key; }
    float *const *scratch() {
        scratchFrames[0] = nextLeft.data();
        scratchFrames[1] = nextRight.data();
        return scratchFrames;
    }
    int64_t playingFrame() { return bypass ? int64_t(dryAt) : voices[active].playing(); }

    void resetVoices() {
        float key = semitones.load(std::memory_order_relaxed);
        float c = correction();
        voices[active].restart(key, c, fed, scratch());
        // At the original key and speed the song plays straight away, without the stretcher's start-up delay.
        bypass = key == 0 && c == 0;
        dryAt = fed;
        toDry = false;
        phase = Phase::steady;
        faded = 0;
    }

    void retarget() {
        float key = semitones.load(std::memory_order_relaxed);
        float c = correction();
        Voice &now = voices[active], &next = voices[1 - active];
        // The tempo correction follows the speed on the voices that run, without a crossfade.
        if (!bypass && now.key + c != now.pitch) now.setPitch(now.key + c);
        bool nextRuns = phase == Phase::warming || (phase == Phase::fading && !toDry);
        if (nextRuns && next.key + c != next.pitch) next.setPitch(next.key + c);
        if (phase == Phase::fading) return;
        if (key == 0 && c == 0 && !bypass && now.key == 0 && phase == Phase::steady && fadeToDry()) return;
        bool differs = bypass ? (key != 0 || c != 0) : key != now.key;
        if (phase == Phase::steady && differs) {
            next.restart(key, c, fed, scratch());
            warmed = 0;
            phase = Phase::warming;
        } else if (phase == Phase::warming && key != next.key) {
            if (!differs) {
                phase = Phase::steady;
            } else {
                next.restart(key, c, fed, scratch());
                warmed = 0;
            }
        } else if (phase == Phase::warming && bypass && key == 0 && c == 0) {
            phase = Phase::steady;
        }
    }

    bool fadeToDry() {
        Voice &now = voices[active];
        if (now.priming) return false;
        int64_t at = now.playing();
        if (at < 0 || uint64_t(at) > fed || fed - uint64_t(at) + maxChunk > dry.capacity) return false;
        dryAt = uint64_t(at);
        toDry = true;
        faded = 0;
        phase = Phase::fading;
        return true;
    }

    void playDry(float *left, float *right, size_t n) {
        dry.read(dryAt, left, right, n);
        dryAt += n;
    }

    bool join(size_t n) {
        Voice &next = voices[1 - active];
        int64_t fill = int64_t(next.output.fill());
        int64_t need = int64_t(n + cushionFrames);
        int64_t skip = std::clamp(playingFrame() - next.playing(), fill - need - int64_t(cushionFrames), fill - need);
        bool settled = next.playing() + skip >= int64_t(next.start);
        if (skip < 0 || !settled) {
            if (warmed < maxWarmFrames || fill < int64_t(n)) return false;
            skip = std::max<int64_t>(0, std::min(skip, fill - int64_t(n)));
        }
        next.output.read += uint64_t(skip);
        next.priming = false;
        faded = 0;
        phase = Phase::fading;
        return true;
    }

    void shift(size_t n) {
        const float *ins[2] = {inLeft.data(), inRight.data()};
        float *scratch[2] = {nextLeft.data(), nextRight.data()};
        Voice &now = voices[active], &next = voices[1 - active];
        dry.write(fed, inLeft.data(), inRight.data(), n);
        if (!bypass) now.feed(ins, n, scratch);
        bool nextRuns = phase == Phase::warming || (phase == Phase::fading && !toDry);
        if (nextRuns) next.feed(ins, n, scratch);
        fed += n;
        if (phase == Phase::warming) {
            warmed += n;
            join(n);
        }
        if (bypass) playDry(outLeft.data(), outRight.data(), n);
        else if (!now.play(outLeft.data(), outRight.data(), n, cushionFrames)) underruns.fetch_add(1, std::memory_order_relaxed);
        if (phase != Phase::fading) return;
        if (toDry) playDry(nextLeft.data(), nextRight.data(), n);
        else next.play(nextLeft.data(), nextRight.data(), n, 0);
        constexpr float quarter = float(M_PI / 2);
        size_t length = toDry ? dryFadeFrames : fadeFrames;
        for (size_t f = 0; f < n; f++) {
            float x = std::min(1.0f, float(faded + f) / float(length));
            float in = toDry ? 0.5f - 0.5f * std::cos(x * float(M_PI)) : std::sin(x * quarter);
            float out = toDry ? 1 - in : std::cos(x * quarter);
            outLeft[f] = outLeft[f] * out + nextLeft[f] * in;
            outRight[f] = outRight[f] * out + nextRight[f] * in;
        }
        faded += n;
        if (faded >= length) {
            if (toDry) {
                bypass = true;
            } else {
                active = 1 - active;
                bypass = false;
            }
            toDry = false;
            phase = Phase::steady;
        }
    }

    // Whether the voice that plays has shifted audio to play, rather than the silence of its start.
    bool pipelineReady() { return bypass || !voices[active].priming; }

    // MARK: The stream

    void readStream(size_t n) {
        uint64_t written = streamWritten.load(std::memory_order_acquire);
        uint64_t read = streamRead.load(std::memory_order_relaxed);
        size_t fill = size_t(written - read);
        float *l = streamOutLeft.data(), *r = streamOutRight.data();
        if (fill > streamMost) {
            // A burst after a stall: the part that would keep the phone far behind the Mac is left out.
            read = written - streamTarget;
            fill = streamTarget;
            streamGain = 0;
        }
        if (streamPriming && fill >= streamTarget + n) streamPriming = false;
        size_t got = streamPriming ? 0 : std::min(n, fill);
        const float step = float(1.0 / (rate * 0.005));
        for (size_t i = 0; i < got; i++) {
            size_t index = size_t((read + i) & (streamCapacity - 1));
            streamGain = std::min(1.0f, streamGain + step);
            l[i] = streamLeft[index] * streamGain;
            r[i] = streamRight[index] * streamGain;
        }
        std::fill(l + got, l + n, 0.0f);
        std::fill(r + got, r + n, 0.0f);
        if (!streamPriming && got < n) {
            streamPriming = true;
            streamGain = 0;
            underruns.fetch_add(1, std::memory_order_relaxed);
        }
        streamRead.store(read + got, std::memory_order_release);
        // The Mac pauses with the phone, so its silence while paused doesn't move the song on.
        if (playing) streamPosition += double(got) * streamClockSpeed.load(std::memory_order_relaxed);
        streamPositionOut.store(streamPosition, std::memory_order_relaxed);
    }

    // MARK: Commands

    void takeCommands() {
        uint32_t loads = loadsAsked.load(std::memory_order_acquire);
        if (loads != loadsTaken) {
            loadsTaken = loads;
            int kind = nextKind.load(std::memory_order_relaxed);
            MESong *next = nextSong.load(std::memory_order_relaxed);
            double start = nextStart.load(std::memory_order_relaxed);
            // A seek asked while nothing rendered (paused, the output stopped) waits here until the next render. A new
            // song or stream drops it, or the new song would start where the old one was moved to.
            if (kind == 1 || kind == 2) {
                uint32_t before = nextSeeks.load(std::memory_order_relaxed);
                if (int32_t(before - seeksTaken) > 0) {
                    seeksTaken = before;
                    seeksDone.store(before, std::memory_order_release);
                }
            }
            if (kind == 1) {
                song = next;
                source = song ? Source::song : Source::none;
                switching = false;
                streamMix = 0;
                position = std::max(0.0, start);
                jump = Jump::none;
                spinLeft = 0;
                endFeeding = false;
                stemsMix = 0;
                stemsArmed = true;
                stemsAwaiting = false;
                resetTimeline(position);
                resetVoices();
                markWritten = 0;
                playing = running = false;
                playGain = 0;
            } else if (kind == 2) {
                song = nullptr;
                source = Source::stream;
                switching = false;
                streamMix = 1;
                streamPosition = start;
                streamPriming = true;
                streamGain = 0;
                streamRead.store(streamWritten.load(std::memory_order_acquire), std::memory_order_release);
                playing = running = false;
                playGain = 0;
            } else if (kind == 3 && next) {
                song = next;
                switching = true;
                switchFrames = 0;
                switchSettle = 0;
                switchWait = 0;
                switchOffset = start;
                position = std::max(0.0, streamPosition + start + rate * 0.12 * streamClockSpeed.load(std::memory_order_relaxed));
                jump = Jump::none;
                spinLeft = 0;
                endFeeding = false;
                stemsMix = 0;
                stemsArmed = true;
                stemsAwaiting = false;
                resetTimeline(position);
                resetVoices();
                markWritten = 0;
            } else if (kind == 4) {
                song = nullptr;
                source = Source::none;
                switching = false;
                playing = running = false;
                playGain = 0;
            }
        }
        uint32_t stemsCount = stemsAsked.load(std::memory_order_acquire);
        if (stemsCount != stemsTaken) {
            stemsTaken = stemsCount;
            stems = nextStems.load(std::memory_order_relaxed);
            stemsMix = 0;
            settleStems();
        }
        bool wantPlay = playWanted.load(std::memory_order_relaxed);
        if (wantPlay != playing) {
            playing = wantPlay;
            if (playing) running = true;
        }
        uint32_t seeks = seeksAsked.load(std::memory_order_acquire);
        if (seeks != seeksTaken) {
            seeksTaken = seeks;
            double target = std::max(0.0, seekTarget.load(std::memory_order_relaxed));
            if (source == Source::stream && !switching) {
                streamPosition = target;
                seeksDone.store(seeks, std::memory_order_release);
            } else if (!running || playGain <= 0) {
                // Nothing is heard: the move is at once, and the voices start over from it.
                position = target;
                resetTimeline(position);
                jump = Jump::none;
                spinLeft = 0;
                endFeeding = false;
                resetVoices();
                markWritten = 0;
                mark(fed, position, 0);
                seeksDone.store(seeks, std::memory_order_release);
            } else {
                jump = Jump::out;
                jumpLeft = jumpFrames;
                jumpTo = target;
                jumpIsSeek = true;
                seekOfJump = seeks;
                spinLeft = 0;
            }
            // A move before the first stems were there leaves nothing to step back to.
            stemsAwaiting = false;
        }
        uint32_t rewinds = rewindsAsked.load(std::memory_order_acquire);
        if (rewinds != rewindsTaken) {
            rewindsTaken = rewinds;
            if (song && source == Source::song) {
                stemsAwaiting = false;
                startSpin(rewindTarget.load(std::memory_order_relaxed));
                playing = running = true;
            }
        }
        // The first stems of the song: from the moment heard when they were asked for, or when the separation started
        // after the ask, once the song was decoded.
        bool wanted = stemsWanted.load(std::memory_order_relaxed);
        if (wanted && stemsArmed && stems && source == Source::song && !switching) {
            stemsArmed = false;
            double heard = positionOf(playingFrame());
            if (!me_stems_ready(stems, uint64_t(std::max(0.0, heard)), uint64_t(std::max(0.0, heard)) + uint64_t(rate * 0.5))) {
                stemsAwaiting = true;
                stemsArrived = false;
                stemsAskedAt = std::max(0.0, heard);
            }
        }
    }

    // The stems of the moment heard when they were asked for are there, with some to spare. Close to that moment, they
    // cross over at once. Further on, the song keeps playing as it was and the state says so: the app fades the song
    // out and moves it back to that moment, and the move ends the wait.
    void checkStemsArrival() {
        if (!stemsAwaiting || stemsArrived || !stems || !song) return;
        if (!stemsWanted.load(std::memory_order_relaxed)) {
            stemsAwaiting = false;
            return;
        }
        uint64_t from = uint64_t(stemsAskedAt);
        if (!me_stems_ready(stems, from, from + uint64_t(rate * 2))) return;
        if (position - stemsAskedAt < rate * 0.4 || spinLeft > 0 || jump != Jump::none) {
            stemsAwaiting = false;
            return;
        }
        stemsArrived = true;
    }

    // Measures `n` frames of the output and keeps the meter with the output frame that they end at.
    void measure(const float *left, const float *right, size_t n) {
        if (n == 0) return;
        float sum = 0;
        for (size_t f = 0; f < n; f++) sum += left[f] * left[f] + right[f] * right[f];
        float seconds = float(double(n) / rate);
        // The power over about 10 ms: a part lasts 6 ms, shorter than a wave of a low note, which would make the
        // level flicker with where the part cuts the wave.
        meterPower += (sum / float(2 * n) - meterPower) * (1.0f - std::exp(-seconds / 0.01f));
        float rms = std::sqrt(std::max(0.0f, meterPower));
        meterLevel = rms > meterLevel ? rms : meterLevel * std::exp(-seconds / 0.25f);
        // A beat stands out from the sound around it: the pulse measures the rise over the average of the last half
        // second or so, which a long loud part catches up with, and ignores near silence, where noise would count.
        meterAverage += (rms - meterAverage) * (1.0f - std::exp(-seconds / 0.6f));
        float rise = rms > 0.003f && meterAverage > 1e-5f ? 20.0f * std::log10(rms / meterAverage) : 0.0f;
        float hit = std::clamp((rise - 1.0f) / 5.0f, 0.0f, 1.0f);
        meterPulse = std::max(hit, meterPulse * std::exp(-seconds / 0.12f));
        outFrames += n;
        uint64_t index = metersWritten.load(std::memory_order_relaxed);
        MeterEntry &entry = meters[index % meterCount];
        entry.frame.store(outFrames, std::memory_order_relaxed);
        entry.level.store(meterLevel, std::memory_order_relaxed);
        entry.pulse.store(meterPulse, std::memory_order_relaxed);
        metersWritten.store(index + 1, std::memory_order_release);
    }

    void render(float *left, float *right, uint32_t frames, uint64_t hostTime) {
        uint64_t firstFrame = outFrames;
        takeCommands();
        checkStemsArrival();
        double heardAtStart = -1;
        bool streamingNow = source == Source::stream && (!switching || streamMix >= 0.5f);
        if (source == Source::stream && streamingNow) heardAtStart = streamPosition;
        const float playStep = float(1.0 / (rate * 0.012));
        for (uint32_t done = 0; done < frames;) {
            size_t n = std::min<size_t>(frames - done, partFrames);
            bool fileRuns = song && (source == Source::song || switching) && running;
            if (source == Source::stream) {
                readStream(n);
            }
            if (fileRuns) {
                retarget();
                if (spinLeft > 0) renderSpin(n);
                else readInput(n);
                shift(n);
                if (heardAtStart < 0) heardAtStart = positionOf(playingFrame() - int64_t(n));
            } else {
                std::fill(outLeft.begin(), outLeft.begin() + long(n), 0.0f);
                std::fill(outRight.begin(), outRight.begin() + long(n), 0.0f);
            }
            if (source == Source::stream) {
                if (switching) {
                    switchFrames += n;
                    // Line the song up with the stream before it is heard, a few times, each once the song read from the
                    // corrected place plays, then cross over.
                    if (streamMix >= 1 && pipelineReady() && switchFrames >= switchWait) {
                        double songHeard = positionOf(playingFrame());
                        double diff = songHeard - (streamPosition + switchOffset);
                        if (std::abs(diff) > rate * 0.002 && switchSettle < 4) {
                            position = std::max(0.0, position - diff);
                            resetTimeline(position);
                            switchSettle++;
                            switchFrames = 0;
                            switchWait = size_t(rate * 0.35);
                        } else {
                            streamMix = 0.999f;
                        }
                    }
                    if (streamMix < 1) {
                        const float step = float(1.0 / (rate * 0.06));
                        for (size_t f = 0; f < n; f++) {
                            streamMix = std::max(0.0f, streamMix - step);
                            float s = std::sin(float(M_PI / 2) * streamMix), o = std::cos(float(M_PI / 2) * streamMix);
                            outLeft[f] = outLeft[f] * o + streamOutLeft[f] * s;
                            outRight[f] = outRight[f] * o + streamOutRight[f] * s;
                        }
                        if (streamMix <= 0) {
                            source = Source::song;
                            switching = false;
                        }
                    } else {
                        std::copy(streamOutLeft.begin(), streamOutLeft.begin() + long(n), outLeft.begin());
                        std::copy(streamOutRight.begin(), streamOutRight.begin() + long(n), outRight.begin());
                    }
                } else {
                    std::copy(streamOutLeft.begin(), streamOutLeft.begin() + long(n), outLeft.begin());
                    std::copy(streamOutRight.begin(), streamOutRight.begin() + long(n), outRight.begin());
                }
            }
            // Play and pause fade over 12 ms; once faded out, nothing runs until play.
            for (size_t f = 0; f < n; f++) {
                playGain = std::clamp(playGain + (playing ? playStep : -playStep), 0.0f, 1.0f);
                outLeft[f] *= playGain;
                outRight[f] *= playGain;
            }
            if (!playing && playGain <= 0) running = false;
            limiter.process(outLeft.data(), outRight.data(), n);
            measure(outLeft.data(), outRight.data(), n);
            std::copy(outLeft.begin(), outLeft.begin() + long(n), left + done);
            std::copy(outRight.begin(), outRight.begin() + long(n), right + done);
            // The song ended once the output plays the end that was fed.
            if (fileRuns && endFeeding && playingFrame() >= int64_t(endFed) && source == Source::song) {
                endFeeding = false;
                playing = false;
                running = false;
                playGain = 0;
                playWanted.store(false, std::memory_order_relaxed);
                ends.fetch_add(1, std::memory_order_release);
            }
            done += uint32_t(n);
        }
        if (stems) publishLevels();
        else
            for (int i = 0; i < stemCount; i++) stemLevel[i].store(stemLevel[i].load(std::memory_order_relaxed) * 0.8f, std::memory_order_relaxed);

        // What plays at hostTime, and how fast it moves on.
        bool streamHeard = source == Source::stream && !(switching && streamMix < 0.5f);
        double heard;
        if (streamHeard) heard = heardAtStart >= 0 ? heardAtStart : streamPosition;
        else if (song && heardAtStart >= 0) heard = heardAtStart;
        else heard = song ? positionOf(playingFrame()) : 0;
        if (song && !streamHeard) heard = std::clamp(heard, 0.0, double(std::max<uint64_t>(1, songLength())));
        double s = streamHeard ? streamClockSpeed.load(std::memory_order_relaxed) : std::clamp(speed.load(std::memory_order_relaxed), 0.5, 1.5);
        bool moving = playing && !waiting && (streamHeard ? !streamPriming : true);
        outPosition.store(heard, std::memory_order_relaxed);
        outRate.store(moving ? s * rate : 0, std::memory_order_relaxed);
        outHostFrame.store(firstFrame, std::memory_order_relaxed);
        outHostTime.store(hostTime, std::memory_order_relaxed);
        outPlaying.store(playing, std::memory_order_relaxed);
        outStreaming.store(streamHeard, std::memory_order_relaxed);
        outWaiting.store(waiting || (streamHeard && streamPriming && playing), std::memory_order_relaxed);
        outStemsPlaying.store(stemsMix >= 0.5f, std::memory_order_relaxed);
        outAwaiting.store(stemsAwaiting, std::memory_order_relaxed);
        outArrived.store(stemsAwaiting && stemsArrived, std::memory_order_relaxed);
        outAwaitedFrame.store(stemsAskedAt, std::memory_order_relaxed);
    }
};

MEEngine *me_create(double rate) { return new MEEngine(rate); }
void me_destroy(MEEngine *engine) { delete engine; }

void me_render(MEEngine *engine, float *left, float *right, uint32_t frames, uint64_t hostTime) {
    engine->rendering.store(true, std::memory_order_seq_cst);
    engine->render(left, right, frames, hostTime);
    engine->renders.fetch_add(1, std::memory_order_seq_cst);
    engine->rendering.store(false, std::memory_order_seq_cst);
}

static void load(MEEngine *engine, int kind, MESong *song, double start) {
    engine->nextSeeks.store(engine->seeksAsked.load(std::memory_order_acquire), std::memory_order_relaxed);
    engine->nextSong.store(song, std::memory_order_relaxed);
    engine->nextStart.store(start, std::memory_order_relaxed);
    engine->nextKind.store(kind, std::memory_order_relaxed);
    engine->loadsAsked.fetch_add(1, std::memory_order_seq_cst);
}

void me_load_song(MEEngine *engine, MESong *song, double startFrame) {
    engine->playWanted.store(false, std::memory_order_relaxed);
    load(engine, 1, song, startFrame);
}

void me_load_stream(MEEngine *engine, double positionFrames) {
    engine->playWanted.store(false, std::memory_order_relaxed);
    load(engine, 2, nullptr, positionFrames);
}

void me_switch_to_song(MEEngine *engine, MESong *song, double offsetFrames) { load(engine, 3, song, offsetFrames); }

void me_unload(MEEngine *engine) {
    engine->playWanted.store(false, std::memory_order_relaxed);
    load(engine, 4, nullptr, 0);
}

void me_quiesce(MEEngine *engine) {
    // A render that started before the last command may still hold what the command replaced; the renders after it
    // take the command first. Without a render under way, the next one takes the command before anything else.
    if (!engine->rendering.load(std::memory_order_seq_cst)) return;
    uint64_t before = engine->renders.load(std::memory_order_seq_cst);
    for (int i = 0; i < 1000 && engine->renders.load(std::memory_order_seq_cst) == before; i++) {
        std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
}

size_t me_stream_write(MEEngine *engine, const float *left, const float *right, size_t frames) {
    uint64_t written = engine->streamWritten.load(std::memory_order_relaxed);
    uint64_t read = engine->streamRead.load(std::memory_order_acquire);
    size_t room = MEEngine::streamCapacity - size_t(written - read) - 1;
    size_t n = std::min(frames, room);
    for (size_t i = 0; i < n; i++) {
        size_t index = size_t((written + i) & (MEEngine::streamCapacity - 1));
        engine->streamLeft[index] = left[i];
        engine->streamRight[index] = right[i];
    }
    engine->streamWritten.store(written + n, std::memory_order_release);
    return n;
}

size_t me_stream_fill(MEEngine *engine) {
    return size_t(engine->streamWritten.load(std::memory_order_acquire) - engine->streamRead.load(std::memory_order_acquire));
}

void me_stream_set_clock_speed(MEEngine *engine, double speed) {
    engine->streamClockSpeed.store(std::clamp(speed, 0.25, 4.0), std::memory_order_relaxed);
}

uint64_t me_stream_read_index(MEEngine *engine, double *position) {
    uint64_t read = engine->streamRead.load(std::memory_order_acquire);
    *position = engine->streamPositionOut.load(std::memory_order_relaxed);
    return read;
}

size_t me_stream_copy(MEEngine *engine, uint64_t index, float *left, float *right, size_t max) {
    uint64_t written = engine->streamWritten.load(std::memory_order_acquire);
    uint64_t oldest = written > MEEngine::streamCapacity / 2 ? written - MEEngine::streamCapacity / 2 : 0;
    if (index < oldest || index >= written) return 0;
    size_t n = size_t(std::min<uint64_t>(max, written - index));
    for (size_t i = 0; i < n; i++) {
        size_t at = size_t((index + i) & (MEEngine::streamCapacity - 1));
        left[i] = engine->streamLeft[at];
        right[i] = engine->streamRight[at];
    }
    return n;
}

uint64_t me_stream_written(MEEngine *engine) { return engine->streamWritten.load(std::memory_order_acquire); }

void me_play(MEEngine *engine, int playing) { engine->playWanted.store(playing != 0, std::memory_order_relaxed); }

void me_seek(MEEngine *engine, double frame) {
    engine->seekTarget.store(frame, std::memory_order_relaxed);
    engine->seeksAsked.fetch_add(1, std::memory_order_release);
}

uint32_t me_seeks_asked(MEEngine *engine) { return engine->seeksAsked.load(std::memory_order_acquire); }

void me_set_loop(MEEngine *engine, double start, double end) {
    engine->loopStart.store(start, std::memory_order_relaxed);
    engine->loopEnd.store(end, std::memory_order_relaxed);
}

void me_rewind(MEEngine *engine, double frame) {
    engine->rewindTarget.store(frame, std::memory_order_relaxed);
    engine->playWanted.store(true, std::memory_order_relaxed);
    engine->rewindsAsked.fetch_add(1, std::memory_order_release);
}

void me_set_semitones(MEEngine *engine, float semitones) {
    engine->semitones.store(std::clamp(semitones, -24.0f, 24.0f), std::memory_order_relaxed);
}

void me_set_speed(MEEngine *engine, double speed) {
    engine->speed.store(std::clamp(speed, 0.5, 1.5), std::memory_order_relaxed);
}

void me_set_stems(MEEngine *engine, MEStems *stems) {
    engine->nextStems.store(stems, std::memory_order_relaxed);
    engine->stemsAsked.fetch_add(1, std::memory_order_seq_cst);
}

void me_stems_enable(MEEngine *engine, int on) { engine->stemsWanted.store(on != 0, std::memory_order_relaxed); }

void me_stems_set_volume(MEEngine *engine, int stem, float volume) {
    if (stem >= 0 && stem < stemCount) engine->stemVolume[stem].store(std::clamp(volume, 0.0f, 1.5f), std::memory_order_relaxed);
}

float me_stems_level(MEEngine *engine, int stem) {
    return stem >= 0 && stem < stemCount ? engine->stemLevel[stem].load(std::memory_order_relaxed) : 0;
}

MEState me_state(MEEngine *engine) {
    MEState state{};
    state.position = engine->outPosition.load(std::memory_order_relaxed);
    state.framesPerSecond = engine->outRate.load(std::memory_order_relaxed);
    state.hostTime = engine->outHostTime.load(std::memory_order_relaxed);
    state.hostFrame = engine->outHostFrame.load(std::memory_order_relaxed);
    state.playing = engine->outPlaying.load(std::memory_order_relaxed) ? 1 : 0;
    state.streaming = engine->outStreaming.load(std::memory_order_relaxed) ? 1 : 0;
    state.waiting = engine->outWaiting.load(std::memory_order_relaxed) ? 1 : 0;
    state.stemsPlaying = engine->outStemsPlaying.load(std::memory_order_relaxed) ? 1 : 0;
    state.stemsAwaiting = engine->outAwaiting.load(std::memory_order_relaxed) ? 1 : 0;
    state.stemsArrived = engine->outArrived.load(std::memory_order_relaxed) ? 1 : 0;
    state.stemsAwaitedFrame = engine->outAwaitedFrame.load(std::memory_order_relaxed);
    state.ends = engine->ends.load(std::memory_order_acquire);
    state.spins = engine->spins.load(std::memory_order_relaxed);
    state.seeksDone = engine->seeksDone.load(std::memory_order_acquire);
    state.underruns = engine->underruns.load(std::memory_order_relaxed);
    state.renders = engine->renders.load(std::memory_order_relaxed);
    return state;
}

MEMeter me_meter(MEEngine *engine, double frame) {
    MEMeter meter{0, 0};
    uint64_t written = engine->metersWritten.load(std::memory_order_acquire);
    // The newest part that ended by `frame`. The slot that the audio thread may be writing is left out.
    uint64_t oldest = written > MEEngine::meterCount ? written - MEEngine::meterCount + 1 : 0;
    for (uint64_t i = written; i > oldest; i--) {
        const auto &entry = engine->meters[(i - 1) % MEEngine::meterCount];
        meter.level = entry.level.load(std::memory_order_relaxed);
        meter.pulse = entry.pulse.load(std::memory_order_relaxed);
        if (double(entry.frame.load(std::memory_order_relaxed)) <= frame) break;
    }
    return meter;
}

size_t me_render_offline(const float *left, const float *right, size_t frames, double rate, double timeRatio,
                         double pitchScale, float **outLeft, float **outRight, int (*progress)(void *context, double done),
                         void *context) {
    *outLeft = nullptr;
    *outRight = nullptr;
    std::vector<float> resultLeft, resultRight;
    resultLeft.reserve(size_t(double(frames) * timeRatio) + 8192);
    resultRight.reserve(resultLeft.capacity());
    if (timeRatio == 1.0 && pitchScale == 1.0) {
        resultLeft.assign(left, left + frames);
        resultRight.assign(right, right + frames);
    } else {
        // The offline mode reads the whole song first, which gives the exact length and no warm-up at the start.
        RubberBandStretcher stretcher(size_t(rate), 2,
                                      RubberBandStretcher::OptionProcessOffline | RubberBandStretcher::OptionEngineFiner,
                                      timeRatio, pitchScale);
        constexpr size_t block = 16384;
        stretcher.setExpectedInputDuration(frames);
        stretcher.setMaxProcessSize(block);
        for (size_t at = 0; at < frames; at += block) {
            size_t n = std::min(block, frames - at);
            const float *planes[2] = {left + at, right + at};
            stretcher.study(planes, n, at + n >= frames);
            if (progress && !progress(context, 0.2 * double(at + n) / double(frames))) return 0;
        }
        std::vector<float> takenLeft(block), takenRight(block);
        auto take = [&] {
            for (int available; (available = stretcher.available()) > 0;) {
                float *planes[2] = {takenLeft.data(), takenRight.data()};
                size_t n = stretcher.retrieve(planes, std::min(size_t(available), block));
                resultLeft.insert(resultLeft.end(), takenLeft.begin(), takenLeft.begin() + long(n));
                resultRight.insert(resultRight.end(), takenRight.begin(), takenRight.begin() + long(n));
            }
        };
        for (size_t at = 0; at < frames; at += block) {
            size_t n = std::min(block, frames - at);
            const float *planes[2] = {left + at, right + at};
            stretcher.process(planes, n, at + n >= frames);
            take();
            if (progress && !progress(context, 0.2 + 0.8 * double(at + n) / double(frames))) return 0;
        }
        while (stretcher.available() >= 0) {
            take();
            if (stretcher.available() == 0) break;
        }
    }
    Limiter limiter(rate);
    size_t count = resultLeft.size();
    resultLeft.resize(count + limiter.lookahead, 0.0f);
    resultRight.resize(count + limiter.lookahead, 0.0f);
    limiter.process(resultLeft.data(), resultRight.data(), resultLeft.size());
    *outLeft = static_cast<float *>(malloc(sizeof(float) * std::max<size_t>(1, count)));
    *outRight = static_cast<float *>(malloc(sizeof(float) * std::max<size_t>(1, count)));
    std::copy(resultLeft.begin() + long(limiter.lookahead), resultLeft.end(), *outLeft);
    std::copy(resultRight.begin() + long(limiter.lookahead), resultRight.end(), *outRight);
    return count;
}

void me_render_free(float *samples) { free(samples); }
