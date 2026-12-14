// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
// Local media reader with persistent playback sessions. All IO uses custom callbacks.
#include <arm_neon.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <poll.h>
#include <sys/time.h>
#include <time.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/resource.h>
#include <unistd.h>
#include "libavcodec/avcodec.h"
#include "libavformat/avformat.h"
#include "libavutil/avutil.h"
#include "libavutil/channel_layout.h"

enum { UNSUPPORTED = 2, LIMIT = 3, IO = 4 };
enum { MAX_PIXELS = 4096 * 2160, MAX_SAMPLES = 1 << 20, MAX_MS = 6 * 3600 * 1000 };
static int64_t remaining;
static unsigned packetCount;
static int inputFD;
// Video and PCM reads of a virtual movie may be far apart. Retain a
// separate demuxer and logical offset for each cursor. Both the PCM and
// predicted video cursors are lazy and read the same inherited descriptor.
enum Tracks { BOTH, VIDEO, AUDIO };
static enum Tracks tracks;
static struct Cursor {
    AVFormatContext *input;
    AVCodecContext *decoder[2];
    int64_t offset, lastStop, frameIndex, audioSamples, audioEnd, pcmStart, aviNext;
    int64_t mp3Offset;
    int16_t *pcm;
    size_t pcmCapacity;
    bool sought, used, contiguous;
    enum Tracks lastTracks;
} movie, soundtrack, prediction, *cursor = &movie, *foreground = &movie;

static int video = -1, audio = -1;
static enum { AVI, ASF, MATROSKA } container;
static int64_t audioOrigin;

static AVRational millis = {1, 1000}, fps;
static int sampleRate, channels, width, height;
static int64_t origin, total, nextFrame, stopFrame, firstSample, stopSample;
static int16_t *sound;
static AVFrame *decoded;
static uint8_t *picture;
static bool draining, haveTail;
static unsigned prerollFragments;
static int64_t aviEmptyTicks;
static bool serving, framed, cancelled;
static const int commands = STDERR_FILENO;  // read end of a dedicated pipe during --serve

static _Noreturn void stop(int reason) { exit(reason); }
static void valid(int condition) { if (!condition) stop(UNSUPPORTED); }
static void check(int result) { valid(result >= 0); }

static int readInput(void *ctx, uint8_t *bytes, int size) {
    int64_t *offset = ctx;
    ssize_t n = pread(inputFD, bytes, size, *offset);
    if (n > 0) *offset += n;
    return n == 0 ? AVERROR_EOF : n < 0 ? AVERROR(errno) : (int)n;
}
static void writeAll(const uint8_t *bytes, int size) {
    for (int pos = 0; pos < size;) {
        ssize_t n = write(STDOUT_FILENO, bytes + pos, size - pos);
        if (n <= 0) stop(errno == ENOSPC ? LIMIT : IO);
        pos += (int)n;
    }
}

// Framed requests are serialized. Finish writing any advertised payload,
// then acknowledge an interruption with a zero size instead of stale data.
static bool interrupted(void) {
    if (!framed || remaining == 0 || cancelled) return cancelled;
    struct pollfd control = { .fd = commands, .events = POLLIN };
    int result = poll(&control, 1, 0);
    if (result < 0 && errno == EINTR) return false;
    if (result < 0) stop(IO);
    if (!result || !(control.revents & POLLIN)) return false;
    char c;
    if (read(commands, &c, 1) != 1 || c != 'X' ||
        read(commands, &c, 1) != 1 || c != '\n') stop(IO);
    cancelled = true;
    return true;
}

static void writeOutput(const uint8_t *bytes, int size) {
    if (size > remaining) stop(LIMIT);
    if (interrupted()) return;
    if (framed) {
        uint32_t length = (uint32_t)size;  // arm64 little-endian
        writeAll((const uint8_t *)&length, sizeof(length));
    }
    writeAll(bytes, size);
    remaining -= size;
}

static int64_t seekFile(void *ctx, int64_t offset, int mode) {
    int64_t *position = ctx, base = 0, target;
    mode &= ~AVSEEK_FORCE;
    if (mode == AVSEEK_SIZE || mode == SEEK_END) {
        struct stat st;
        if (fstat(inputFD, &st)) return AVERROR(errno);
        if (mode == AVSEEK_SIZE) return st.st_size;
        base = st.st_size;
    } else if (mode == SEEK_CUR) base = *position;
    else if (mode != SEEK_SET) return AVERROR(EINVAL);
    if (__builtin_add_overflow(base, offset, &target) || target < 0) return AVERROR(EINVAL);
    *position = target;
    return target;
}

static bool isWMA(enum AVCodecID id) {
    return id == AV_CODEC_ID_WMAV1 || id == AV_CODEC_ID_WMAV2;
}

static bool allowed(enum AVCodecID id) {
#ifdef VN_RELEASE
    // Reject unsupported combinations before FFmpeg analyzes the streams.
    if (container == AVI)
        return id == AV_CODEC_ID_MPEG4 || id == AV_CODEC_ID_MP3 || id == AV_CODEC_ID_PCM_S16LE;
    return container == MATROSKA && (id == AV_CODEC_ID_VP8 || id == AV_CODEC_ID_OPUS || id == AV_CODEC_ID_VORBIS);
#else
    switch (container) {
        case AVI:
            return id == AV_CODEC_ID_MPEG4 || id == AV_CODEC_ID_MSMPEG4V3 ||
                   id == AV_CODEC_ID_PCM_S16LE || id == AV_CODEC_ID_MP3 ||
                   isWMA(id);
        case ASF:
            return id == AV_CODEC_ID_WMV1 || id == AV_CODEC_ID_WMV2 ||
                   id == AV_CODEC_ID_MPEG4 || id == AV_CODEC_ID_MJPEG ||
                   isWMA(id) || id == AV_CODEC_ID_MP3 || id == AV_CODEC_ID_PCM_S16LE;
        case MATROSKA:
            return id == AV_CODEC_ID_VP8 || id == AV_CODEC_ID_VP9 ||
                   id == AV_CODEC_ID_OPUS || id == AV_CODEC_ID_VORBIS;
    }
    return false;
#endif
}

static void openDecoder(unsigned i) {
    AVCodecParameters *p = cursor->input->streams[i]->codecpar;
    const AVCodec *codec = avcodec_find_decoder(p->codec_id);
    valid(codec != NULL);
    AVCodecContext *d = cursor->decoder[i] = avcodec_alloc_context3(codec);
    if (!d) stop(LIMIT);
    check(avcodec_parameters_to_context(d, p));
    d->thread_count = 1;
    // Bound the extra reference pictures to SD/HD VP8 and VP9 sessions.
    // Tiny clips gain little. Larger frames already use substantial memory.
    int64_t pixels = (int64_t)p->width * p->height;
    if (serving && (p->codec_id == AV_CODEC_ID_VP8 || p->codec_id == AV_CODEC_ID_VP9) &&
        pixels >= 640 * 360 && pixels <= 1920 * 1088) {
        d->thread_type = FF_THREAD_FRAME;
        d->thread_count = 3;
    }
    d->max_pixels = MAX_PIXELS;
    d->max_samples = MAX_SAMPLES;
    d->pkt_timebase = cursor->input->streams[i]->time_base;
    d->err_recognition = AV_EF_EXPLODE;
    check(avcodec_open2(d, codec, NULL));
}

static void openDemuxer(void) {
    cursor->input = avformat_alloc_context();
    uint8_t *buffer = av_malloc(65536);
    if (!cursor->input || !buffer) stop(LIMIT);
    cursor->input->pb = avio_alloc_context(buffer, 65536, 0, &cursor->offset, readInput, NULL, seekFile);
    if (!cursor->input->pb) stop(LIMIT);
    cursor->input->flags |= AVFMT_FLAG_CUSTOM_IO;
    cursor->input->max_streams = 2;
    cursor->input->probesize = 4 << 20;
    cursor->input->max_analyze_duration = AV_TIME_BASE;
    cursor->input->fps_probe_size = 24;
    const char *names[] = { "avi", "asf", "matroska" };
    const AVInputFormat *format = av_find_input_format(names[container]);
    valid(format != NULL);
    check(avformat_open_input(&cursor->input, NULL, format, NULL));
    // Reject unexpected tracks before stream analysis can select an
    // unrelated decoder. Keep probing disabled for unlisted codec IDs.
    valid(cursor->input->nb_streams >= 1 && cursor->input->nb_streams <= 2);
    for (unsigned i = 0; i < cursor->input->nb_streams; i++)
        valid(allowed(cursor->input->streams[i]->codecpar->codec_id));
}

#ifdef VN_RELEASE
static void requireVisible(const AVPacket *packet) {
    valid(packet->data && packet->size >= 3 && (packet->data[0] & 0x10));
}

// Refuse common alternate-reference streams before announcing readiness.
// Limit the lookahead and reopen at byte zero to preserve audio priming.
// submitPacket still checks every picture, including after a seek.
static void checkOpeningPictures(void) {
    AVPacket *packet = av_packet_alloc();
    if (!packet) stop(LIMIT);
    int pictures = 0;
    for (int i = 0; i < 128 && pictures < 24 && cursor->offset < (4 << 20); i++) {
        if (av_read_frame(cursor->input, packet) < 0) break;
        valid((unsigned)packet->stream_index < cursor->input->nb_streams);
        if (cursor->input->streams[packet->stream_index]->codecpar->codec_id == AV_CODEC_ID_VP8) {
            requireVisible(packet);
            pictures++;
        }
        av_packet_unref(packet);
    }
    av_packet_free(&packet);
    AVIOContext *io = cursor->input->pb;
    avformat_close_input(&cursor->input);
    av_freep(&io->buffer);
    avio_context_free(&io);
    cursor->offset = 0;
}
#endif

// Only a regular file descriptor inherited from the player is accepted.
static void openInput(void) {
    AVFormatContext *reference = movie.input;
    inputFD = STDIN_FILENO;
    valid((fcntl(inputFD, F_GETFL) & O_ACCMODE) == O_RDONLY);
    struct stat st;
    if (inputFD < 0 || fstat(inputFD, &st) || !S_ISREG(st.st_mode)) stop(IO);
    if (st.st_size > (INT64_C(64) << 30)) stop(LIMIT);
    openDemuxer();
#ifdef VN_RELEASE
    if (!reference && container == MATROSKA) {
        checkOpeningPictures();
        openDemuxer();
    }
#endif
    AVDictionary *options[2] = {NULL, NULL};
    for (unsigned i = 0; i < cursor->input->nb_streams; i++) {
        check(av_dict_set_int(&options[i], "max_pixels", MAX_PIXELS, 0));
        check(av_dict_set_int(&options[i], "max_samples", MAX_SAMPLES, 0));
        check(av_dict_set_int(&options[i], "threads", 1, 0));
    }
    check(avformat_find_stream_info(cursor->input, options));
    for (unsigned i = 0; i < 2; i++) av_dict_free(&options[i]);
    valid(cursor->input->nb_streams >= 1 && cursor->input->nb_streams <= 2);
    if (reference) valid(cursor->input->nb_streams == reference->nb_streams);
    for (unsigned i = 0; i < cursor->input->nb_streams; i++) {
        AVCodecParameters *p = cursor->input->streams[i]->codecpar;
        valid(allowed(p->codec_id) && avcodec_get_type(p->codec_id) == p->codec_type);
        valid(cursor->input->streams[i]->time_base.num > 0 && cursor->input->streams[i]->time_base.den > 0);
        if (reference) {
            AVStream *original = reference->streams[i];
            valid(original->codecpar->codec_id == p->codec_id &&
                  av_cmp_q(original->time_base, cursor->input->streams[i]->time_base) == 0);
            if ((int)i == audio) valid(p->sample_rate == sampleRate && p->ch_layout.nb_channels == channels);
            if ((int)i == video) valid(p->width == width && p->height == height);
            if (cursor == &movie || (int)i == (cursor == &soundtrack ? audio : video)) openDecoder(i);
            continue;
        }
        switch (p->codec_type) {
            case AVMEDIA_TYPE_VIDEO:
                if (p->codec_id == AV_CODEC_ID_VP9) valid(p->profile == 0);
                valid(video < 0 && p->width > 0 && p->height > 0 &&
                      p->width <= 4096 && p->height <= 2160 && !(p->width % 2));
                width = p->width;
                height = p->height;
                video = (int)i;
                break;
            case AVMEDIA_TYPE_AUDIO:
                valid(audio < 0 && p->sample_rate >= 8000 && p->sample_rate <= 48000 &&
                      p->ch_layout.nb_channels >= 1 && p->ch_layout.nb_channels <= 2);
                audio = (int)i;
                break;
            default: stop(UNSUPPORTED);
        }
        openDecoder(i);
    }
    if (reference) return;
    valid(video >= 0 && width == cursor->decoder[video]->width && height == cursor->decoder[video]->height);
    if (cursor->decoder[video]->codec_id == AV_CODEC_ID_MJPEG)
        valid(audio >= 0 && isWMA(cursor->decoder[audio]->codec_id));
    if (cursor->decoder[video]->codec_id == AV_CODEC_ID_VP9)
        valid(audio >= 0 && cursor->decoder[audio]->codec_id == AV_CODEC_ID_VORBIS);
}

// Expand 4:2:0 to packed 4:2:2 with no compressed video encoder.
static void packVideo(AVFrame *f, uint8_t *out) {
    int w = f->width, h = f->height;
    bool yuv422 = f->format == AV_PIX_FMT_YUV422P || f->format == AV_PIX_FMT_YUVJ422P;
    bool full = f->format == AV_PIX_FMT_YUVJ420P || f->format == AV_PIX_FMT_YUVJ422P ||
                f->color_range == AVCOL_RANGE_JPEG;
    valid(yuv422 || f->format == AV_PIX_FMT_YUV420P || f->format == AV_PIX_FMT_YUVJ420P);
    for (int y = 0; y < h; y++) {
        const uint8_t *luma = f->data[0] + y * f->linesize[0];
        const uint8_t *u = f->data[1] + (yuv422 ? y : y/2) * f->linesize[1];
        const uint8_t *v = f->data[2] + (yuv422 ? y : y/2) * f->linesize[2];
        // The UYVY movie uses video range. Map JPEG's 0...255 samples
        // to 16...235 (luma) and 16...240 (chroma) before interleaving.
        if (full) {
            for (int x = 0; x < w; x += 2) {
                *out++ = 16 + (*u++ * 224 + 127) / 255;
                *out++ = 16 + (luma[x] * 219 + 127) / 255;
                *out++ = 16 + (*v++ * 224 + 127) / 255;
                *out++ = 16 + (luma[x+1] * 219 + 127) / 255;
            }
            continue;
        }
        // Interleave 32 pixels per iteration on arm64. No padding reads.
        int x = 0;
        for (; x <= w - 32; x += 32) {
            uint8x16x2_t yPair = vld2q_u8(luma + x);
            uint8x16x4_t uyvy = {{vld1q_u8(u), yPair.val[0], vld1q_u8(v), yPair.val[1]}};
            vst4q_u8(out, uyvy);
            u += 16;
            v += 16;
            out += 64;
        }
        for (; x < w; x += 2) {
            *out++ = *u++; *out++ = luma[x]; *out++ = *v++; *out++ = luma[x+1];
        }
    }
}
static void packAudio(AVFrame *f, int16_t *out) {
    int count = f->nb_samples, channels = f->ch_layout.nb_channels;
    if (f->format == AV_SAMPLE_FMT_S16) {
        memcpy(out, f->data[0], count * channels * sizeof(*out));
        return;
    }
    valid(f->format == AV_SAMPLE_FMT_FLTP);
    for (int n = 0; n < count; n++)
        for (int c = 0; c < channels; c++) {
            float value = ((float *)f->data[c])[n];
            *out++ = (int16_t)lrintf(fmaxf(-32768, fminf(32767, value * 32768)));
        }
}

static void describe(bool print) {
    AVStream *v = cursor->input->streams[video];
    fps = av_guess_frame_rate(cursor->input, v, NULL);
    valid(fps.num > 0 && fps.num <= 1000000 && fps.den > 0 && fps.den <= 100000 &&
          av_q2d(fps) >= 1 && av_q2d(fps) <= 120);
    origin = v->start_time == AV_NOPTS_VALUE ? 0 : av_rescale_q(v->start_time, v->time_base, millis);
    // ASF and WebM commonly include short encoder priming offsets.
    valid(origin >= 0 && origin <= (container == AVI ? 0 : 1000));
    if (audio >= 0) {
        AVStream *a = cursor->input->streams[audio];
        audioOrigin = a->start_time == AV_NOPTS_VALUE ? 0 : av_rescale_q(a->start_time, a->time_base, millis);
        valid(audioOrigin >= -1000 && audioOrigin <= 1000 && (container != AVI || audioOrigin == 0));
    }
    if (v->duration > 0) {
        int64_t span = v->duration;
        if (container == ASF) {
            int64_t shift = av_rescale_q(origin, millis, v->time_base);
            valid(shift >= 0 && shift < span);
            span -= shift;
        }
        valid(av_compare_ts(span, v->time_base, MAX_MS + 2000, millis) <= 0);
        total = av_rescale_q(span, v->time_base, av_inv_q(fps));
    } else {
        valid(cursor->input->duration > origin * 1000 && cursor->input->duration <= (MAX_MS + 2000LL) * 1000);
        total = av_rescale_q(cursor->input->duration - origin * 1000, AV_TIME_BASE_Q, av_inv_q(fps));
    }
    // A muxer can insert one or more empty AVI ticks after picture zero
    // when interleaving primed audio. Normalize only that indexed gap.
    if (container == AVI && audio >= 0 &&
        (cursor->decoder[video]->codec_id == AV_CODEC_ID_MSMPEG4V3 ||
         cursor->decoder[audio]->codec_id == AV_CODEC_ID_MP3 ||
         isWMA(cursor->decoder[audio]->codec_id))) {
        const AVIndexEntry *first = avformat_index_get_entry(v, 0);
        const AVIndexEntry *second = avformat_index_get_entry(v, 1);
        if (first && second && first->timestamp == 0 && second->timestamp > 1 &&
            av_cmp_q(v->time_base, av_inv_q(fps)) == 0) {
            valid(second->timestamp <= 1 + ceil(av_q2d(fps) / 5));
            aviEmptyTicks = second->timestamp - 1;
            valid(total > aviEmptyTicks);
            total -= aviEmptyTicks;
        }
    }
    valid(total > 0 && total <= 2000000);
    int64_t duration = av_rescale_q(total, av_inv_q(fps), millis);
    valid(duration > 0 && duration <= MAX_MS);
    if (audio >= 0) {
        sampleRate = cursor->decoder[audio]->sample_rate;
        channels = cursor->decoder[audio]->ch_layout.nb_channels;
        valid(sampleRate >= 8000 && sampleRate <= 48000 && channels >= 1 && channels <= 2);
    }
    if (print)
        printf("%d %d %d %d %lld %d %d %lld\n", width, height,
               fps.num, fps.den, (long long)total, sampleRate, channels, (long long)duration);
}

static int64_t sampleAt(int64_t index) {
    return av_rescale_rnd(index, (int64_t)sampleRate * fps.den, fps.num, AV_ROUND_DOWN);
}

// Some CBR AVI files split MP3 frames between interleaved chunks. After
// resynchronization, their chunk timestamp may be one MP3 frame off.
// Locate the first fragment in the existing index without rereading media.
static int64_t fragmentOffset(const AVPacket *packet) {
    AVStream *a = cursor->input->streams[audio];
    int index = av_index_search_timestamp(a, packet->dts, AVSEEK_FLAG_BACKWARD);
    if (index < 0 || index > 1000000 || packet->pos < 8) return -1;
    const AVIndexEntry *first = avformat_index_get_entry(a, index);
    if (!first || first->pos != packet->pos - 8) return -1;
    int64_t bytes = 0;
    for (int j = 0; j < index; j++) {
        const AVIndexEntry *e = avformat_index_get_entry(a, j);
        if (!e || e->size < 0) return -1;
        bytes += e->size;
    }
    return bytes;
}

static int64_t audioStart(int i, AVFrame *f) {
    AVRational clock = cursor->input->streams[i]->time_base;
    enum AVCodecID id = cursor->decoder[i]->codec_id;
    int priming = 0;
    if (container == AVI && isWMA(id)) {
        // WMA removes two transform blocks after a reset. AVI muxers
        // compensate for the first in the initial video tick gap.
        if (sampleRate <= 16000) priming = 512;
        else if (sampleRate <= 22050 || (sampleRate <= 32000 && id == AV_CODEC_ID_WMAV1)) priming = 1024;
        else priming = 2048;
    }
    if (container == AVI && !cursor->sought) return priming;
    valid(f->best_effort_timestamp != AV_NOPTS_VALUE);
    if (container == AVI) {
        // Work in samples, not milliseconds, even at 44.1 kHz.
        int64_t at = av_rescale_q(f->best_effort_timestamp, clock, (AVRational){1, sampleRate});
        valid(at >= -sampleRate && at <= firstSample + sampleRate);
        at -= priming;
        if (id == AV_CODEC_ID_MP3 && cursor->mp3Offset >= 0) {
            int64_t rate = cursor->input->streams[i]->codecpar->bit_rate;
            if (rate >= 8000 && rate <= 320000 && (f->nb_samples == 576 || f->nb_samples == 1152)) {
                int64_t frame = av_rescale(cursor->mp3Offset, 8LL * sampleRate, rate * f->nb_samples);
                int64_t sample = frame * f->nb_samples;
                int64_t bytes = av_rescale(sample, rate, 8LL * sampleRate);
                // Byte-clock CBR streams can accumulate encoder padding.
                // Otherwise require agreement to within a single byte.
                bool byteClock = clock.num == 1 && 8LL * clock.den == rate;
                int64_t tolerance = byteClock ? rate * f->nb_samples / (32 * sampleRate) : 1;
                if (llabs(bytes - cursor->mp3Offset) <= tolerance && llabs(sample - at) <= f->nb_samples)
                    at = sample;
            }
        }
        valid(at >= -sampleRate && at <= firstSample);
        return at;
    }
    // ASF and WebM clocks have millisecond precision. Recover the sample
    // grid so independent seeks do not insert clicks at block joins.
    int64_t at = av_rescale_q(f->best_effort_timestamp, clock, millis);
    valid(at >= -1000 && at <= MAX_MS + 2000);
    int quantum, phase = 0;
    int64_t base = audioOrigin;
    switch (id) {
        case AV_CODEC_ID_WMAV1:
        case AV_CODEC_ID_WMAV2:
            quantum = 512;
            break;
        case AV_CODEC_ID_MP3:
            quantum = f->nb_samples;
            break;
        case AV_CODEC_ID_VORBIS:
            quantum = 64;
            base = origin;
            break;
        case AV_CODEC_ID_OPUS: {
            // Opus packets span multiples of 2.5 ms, but codec delay need
            // not. Align the end of the first frame to handle both a trimmed
            // opening packet and a full packet decoded after a seek.
            int delay = cursor->decoder[i]->initial_padding;
            valid(delay >= 0 && delay <= 65535 && sampleRate == 48000);
            quantum = 120;
            base += av_rescale(delay, 1000, sampleRate);
            phase = (delay + f->nb_samples) % quantum;
            break;
        }
        case AV_CODEC_ID_PCM_S16LE:
            quantum = 64;
            break;
        default: stop(UNSUPPORTED);
    }
    int64_t offset = av_rescale((at - base) * sampleRate + phase * 1000, 1, 1000 * quantum) * quantum
                   - phase + av_rescale(base - origin, sampleRate, 1000);
    valid(offset >= -sampleRate && offset <= (cursor->sought ? firstSample : sampleRate));
    return offset;
}

static bool needed(int i) {
    return i == video ? tracks != AUDIO && nextFrame < stopFrame
                      : tracks != VIDEO && cursor->audioEnd < stopSample;
}

// A decoded audio frame can straddle two or more output blocks.
static void copyAudio(void) {
    int64_t left = FFMAX(firstSample, cursor->pcmStart), right = FFMIN(stopSample, cursor->audioEnd);
    if (left < right)
        memcpy(sound + (left - firstSample) * channels,
               cursor->pcm + (left - cursor->pcmStart) * channels, (right - left) * 2 * channels);
}

// Use the very same presentation grid for normal reads and speculative
// decoding. ASF and Matroska timestamps can include a short encoder delay.
static int64_t timedVideoFrame(const AVStream *stream, int64_t stamp) {
    if (stamp == AV_NOPTS_VALUE) return -1;
    int64_t at = av_rescale_q(stamp, stream->time_base, millis);
    if (at < origin || at > MAX_MS + 2000) return -1;
    return av_rescale_q(at - origin, millis, av_inv_q(fps));
}

static int64_t videoTimestamp(const AVStream *stream, int64_t frame, int leadMS) {
    int64_t pts = origin + av_rescale_q(frame, av_inv_q(fps), millis);
    return av_rescale_q(FFMAX(origin, pts - leadMS), millis, stream->time_base);
}

static void consumeBlock(int i, AVFrame *f) {
    valid(!(f->flags & AV_FRAME_FLAG_CORRUPT));
    if (i == video) {
        int64_t frame = cursor->frameIndex++;
        if (container != AVI) {
            frame = timedVideoFrame(cursor->input->streams[i], f->best_effort_timestamp);
            valid(frame >= 0 && frame <= total + 1);
        } else if (cursor->sought || cursor->decoder[i]->codec_id == AV_CODEC_ID_MSMPEG4V3) {
            // AVI indexes decoding ticks. Compensate for picture reordering.
            if (f->best_effort_timestamp == AV_NOPTS_VALUE) {
                valid(draining && cursor->aviNext >= 0);
                frame = cursor->aviNext;
            } else {
                frame = av_rescale_q(f->best_effort_timestamp, cursor->input->streams[i]->time_base, av_inv_q(fps));
                valid(frame >= 0 && frame <= total + aviEmptyTicks + 1);
                frame -= cursor->decoder[i]->has_b_frames != 0;
                if (frame > 0) frame -= aviEmptyTicks;
            }
            cursor->aviNext = frame + 1;
        }
        // A single trailing hold at EOF can account for an empty tick.
        bool tail = stopFrame == total && frame == total - 2;
        if ((frame < nextFrame && !tail) || nextFrame >= stopFrame) return;
        // Never silently substitute unrelated samples when seeking or handling VFR.
        valid(frame == nextFrame || (tail && frame + 1 == nextFrame));
        valid(f->width == width && f->height == height);
        packVideo(f, picture);
        haveTail = tail;
        if (frame < nextFrame) return;
        writeOutput(picture, 2 * f->width * f->height);
        nextFrame++;
    } else {
        valid(f->nb_samples > 0 && f->nb_samples <= MAX_SAMPLES && f->sample_rate == sampleRate &&
              f->ch_layout.nb_channels == channels);

        if (!cursor->audioSamples) cursor->audioEnd = audioStart(i, f);
        cursor->pcmStart = cursor->audioEnd;
        cursor->audioSamples += f->nb_samples;
        cursor->audioEnd += f->nb_samples;
        if (cursor->audioEnd <= firstSample) return;
        size_t neededBytes = f->nb_samples * 2 * channels;
        if (neededBytes > cursor->pcmCapacity) {
            cursor->pcm = av_realloc(cursor->pcm, neededBytes);
            if (!cursor->pcm) stop(LIMIT);
            cursor->pcmCapacity = neededBytes;
        }
        packAudio(f, cursor->pcm);
        copyAudio();
    }
}

static void receiveFrames(int i) {
    if (!decoded && !(decoded = av_frame_alloc())) stop(LIMIT);
    while (needed(i) && !cancelled) {
        int r = avcodec_receive_frame(cursor->decoder[i], decoded);
        if (r == AVERROR_EOF || r == AVERROR(EAGAIN)) break;
        check(r);
        consumeBlock(i, decoded);
    }
}

// Decode all reference pictures. Only discard earlier non-reference
// pictures, retaining room for packed and delayed frames near the target.
static void preroll(const AVPacket *packet, int64_t target) {
    bool early = cursor->sought && packet && packet->dts >= 0 &&
                 av_compare_ts(packet->dts, cursor->input->streams[video]->time_base,
                               target - 4, av_inv_q(fps)) < 0;
    cursor->decoder[video]->skip_frame = early ? AVDISCARD_NONREF : AVDISCARD_DEFAULT;
}

static int submitPacket(AVCodecContext *decoder, const AVPacket *packet) {
#ifdef VN_RELEASE
    // One visible picture per VP8 packet, including seek preroll.
    if (decoder->codec_id == AV_CODEC_ID_VP8 && packet)
        requireVisible(packet);
#endif
    return avcodec_send_packet(decoder, packet);
}

static void decode(int i, const AVPacket *packet) {
    if (i == video && cursor->decoder[i]->codec_id == AV_CODEC_ID_MPEG4 && serving)
        preroll(packet, nextFrame);
    int result = submitPacket(cursor->decoder[i], packet);
    // Interleaved AVI seeks can start inside a split MP3 frame. Allow
    // the parser to resynchronize only before the requested interval.
    if (container == AVI && result == AVERROR_INVALIDDATA && cursor->sought && packet && i == audio &&
        cursor->decoder[i]->codec_id == AV_CODEC_ID_MP3 && !cursor->audioSamples && packet->dts >= 0 &&
        ++prerollFragments <= 12) {
        int64_t at = av_rescale_q(packet->dts, cursor->input->streams[i]->time_base, (AVRational){1, sampleRate});
        if (at >= 0 && at < firstSample - sampleRate / 10) {
            if (prerollFragments == 1) cursor->mp3Offset = fragmentOffset(packet);
            if (cursor->mp3Offset >= 0) cursor->mp3Offset += packet->size;
            return;
        }
    }
    check(result);
    receiveFrames(i);
}

static int64_t frameNumber(const char *text) {
    char *end;
    errno = 0;
    long long n = strtoll(text, &end, 10);
    valid(!errno && end != text && !*end && n >= 0 && n <= total);
    return n;
}

// Interleaved packets for one track can arrive while we finish the other.
// Preserve compressed packets for the next adjacent request. If the file
// is unusually skewed, bound memory and seek instead of growing the queue.
enum { MAX_PENDING = 128, MAX_PENDING_BYTES = 4 << 20 };
static AVPacket *pending[MAX_PENDING];
static int pendingHead, pendingCount;
static size_t pendingBytes;

static AVPacket *takePacket(void) {
    AVPacket *p = pending[pendingHead];
    pendingHead = (pendingHead + 1) % MAX_PENDING;
    pendingCount--;
    pendingBytes -= p->buf->size;
    return p;
}

static void discardPackets(void) {
    while (pendingCount) {
        AVPacket *p = takePacket();
        av_packet_free(&p);
    }
}

static void holdPacket(const AVPacket *p) {
    if (!cursor->contiguous || tracks != BOTH) return;
    if (pendingCount == MAX_PENDING || p->size < 0 || p->side_data_elems || !p->buf ||
        p->buf->size > MAX_PENDING_BYTES - pendingBytes) {
        cursor->contiguous = false;
        discardPackets();
        return;
    }
    AVPacket *saved = av_packet_clone(p);
    if (!saved) stop(LIMIT);
    pending[(pendingHead + pendingCount) % MAX_PENDING] = saved;
    pendingBytes += saved->buf->size;
    pendingCount++;
}

// Without idx1 the AVI demuxer can mark every DivX 3 chunk as a keyframe.
// Verify the two picture-type bits in the payload before trusting a seek.
// pread leaves the buffered demuxer position intact.
static int64_t seekTimestamp(AVStream *v, int64_t timestamp) {
    if (container != AVI || v->codecpar->codec_id != AV_CODEC_ID_MSMPEG4V3 || !timestamp)
        return timestamp;
    int last = av_index_search_timestamp(v, timestamp, AVSEEK_FLAG_BACKWARD);
    for (int j = last; j >= 0 && last - j < 4096; j--) {
        const AVIndexEntry *e = avformat_index_get_entry(v, j);
        if (!e || !(e->flags & AVINDEX_KEYFRAME) || e->size <= 0 || e->pos < 0) continue;
        if (interrupted()) return 0;
        uint8_t header[9];
        if (pread(inputFD, header, sizeof(header), e->pos) != sizeof(header)) stop(IO);
        if (header[0] == '0' && header[1] == '0' + video && header[2] == 'd' &&
            (header[3] == 'c' || header[3] == 'b') && !(header[8] & 0xc0))
            return e->timestamp;
    }
    return 0;
}

static void resetPosition(void) {
    if (cursor == &movie) discardPackets();
    cursor->frameIndex = cursor->audioSamples = cursor->audioEnd = 0;
    cursor->mp3Offset = -1;
    prerollFragments = 0;
    cursor->aviNext = -1;
    int64_t pts = origin + av_rescale_q(nextFrame, av_inv_q(fps), millis);
    int lead = audio < 0 || tracks == VIDEO ? 100 : (container == AVI ? 250 : 500);
    // Low-rate MP3 needs more decoded samples to fill its bit reservoir
    // after a seek. Keep the existing lead at standard music sample rates.
    if (container == AVI && tracks != VIDEO && audio >= 0 && sampleRate <= 24000 &&
        cursor->decoder[audio]->codec_id == AV_CODEC_ID_MP3)
        lead = (int)av_rescale_rnd(20 * 576, 1000, sampleRate, AV_ROUND_UP);
    cursor->sought = pts > origin + lead;
    if (container == MATROSKA && tracks != VIDEO && audio >= 0 && !cursor->sought && cursor->used) {
        // Video cues skip the leading Opus/Vorbis priming packet. Read
        // from byte zero only when returning to the very start with audio.
        AVFormatContext *old = cursor->input;
        AVIOContext *io = old->pb;
        for (unsigned i = 0; i < old->nb_streams; i++) avcodec_free_context(&cursor->decoder[i]);
        cursor->offset = 0;
        openInput();
        avformat_close_input(&old);
        av_freep(&io->buffer);
        avio_context_free(&io);
    } else if (cursor->sought || cursor->used) {
        // Use the same interleave boundary even for PCM-only requests.
        // AVI MP3 indexing can split samples and drift on an audio-only seek.
        AVStream *v = cursor->input->streams[video];
        int64_t timestamp = videoTimestamp(v, nextFrame, lead);
        timestamp = seekTimestamp(v, timestamp);
        if (cancelled) return;
        check(av_seek_frame(cursor->input, video, timestamp, AVSEEK_FLAG_BACKWARD));
        for (unsigned i = 0; i < cursor->input->nb_streams; i++) {
            if (!cursor->decoder[i]) continue;
            // Audio priming and WMA overlap state can survive a buffer flush.
            if (cursor->used && (int)i == audio && (!cursor->sought || isWMA(cursor->decoder[audio]->codec_id))) {
                avcodec_free_context(&cursor->decoder[i]);
                openDecoder(i);
            }
            avcodec_flush_buffers(cursor->decoder[i]);
        }
    }
    cursor->used = true;
}

// AVI may index every decoding tick. ASF and Matroska can have sparse
// seek points in a different time base. Treat them only as hints and always
// verify the actual presentation time before handing off a prediction.
static int64_t previousKey(int64_t target) {
    AVStream *v = movie.input->streams[video];
    if (container != AVI) {
        if (v->codecpar->codec_id == AV_CODEC_ID_MJPEG || target < 1 || target >= total) return -1;
        int key = av_index_search_timestamp(v, videoTimestamp(v, target, 100), AVSEEK_FLAG_BACKWARD);
        const AVIndexEntry *e = key < 0 ? NULL : avformat_index_get_entry(v, key);
        if (!e || !(e->flags & AVINDEX_KEYFRAME) || e->pos < 0 || e->timestamp < 0) return -1;
        int64_t frame = e->timestamp == 0 ? 0 : timedVideoFrame(v, e->timestamp);
        return frame <= target ? frame : -1;
    }
    if (v->codecpar->codec_id != AV_CODEC_ID_MPEG4 ||
        av_cmp_q(v->time_base, av_inv_q(fps)) != 0) return -1;
    int count = avformat_index_get_entries_count(v);
    if (count < total || count > total + 8 || target < 1 || target >= total) return -1;
    int64_t stamp = target + aviEmptyTicks;
    int key = av_index_search_timestamp(v, FFMAX(0, stamp - 4), AVSEEK_FLAG_BACKWARD);
    if (key < 0) return -1;
    const AVIndexEntry *e = avformat_index_get_entry(v, key);
    if (!e || e->pos < 0 || !e->size || !(e->flags & AVINDEX_KEYFRAME) ||
        e->timestamp < 0 || e->timestamp > stamp - 4) return -1;
    return FFMAX(0, e->timestamp - aviEmptyTicks);
}

static bool waiting(void) {
    struct pollfd control = { .fd = commands, .events = POLLIN };
    return poll(&control, 1, 0) != 0;
}

static bool canAdvance(struct Cursor *c, int64_t target, int64_t key) {
    return c->contiguous && c->lastTracks == VIDEO && c->lastStop <= target &&
           (c->lastStop == target ||
            (key >= 0 && c->lastStop > key && (container == AVI || target - c->lastStop <= 60)));
}

static struct Cursor *otherVideo(void) {
    return foreground == &movie ? &prediction : &movie;
}

// P is advisory. Stop on any new command, decode error or budget overrun.
// Read no control bytes here and never emit a response for a prediction.
static void predict(const char *argument) {
    char *end;
    int64_t target = strtoll(argument, &end, 10);
    if (end == argument || *end || target < 1 || target >= total || waiting()) return;
    int64_t key = previousKey(target);
    if (key < 0 || target - key < 12 || target - key > 512 || width * height > 1920 * 1088) return;
    if (canAdvance(foreground, target, key) && target - foreground->lastStop < 12) return;
    cursor = otherVideo();
    bool resume = cursor->sought && canAdvance(cursor, target, key);
    if (resume && cursor->lastStop == target) return;
    uint64_t deadline = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + 400000000;
    if (!cursor->input) openInput();
    cursor->contiguous = false;
    AVCodecContext *d = cursor->decoder[video];
    if (!resume) {
        int64_t ts = container == AVI ? (key ? key + aviEmptyTicks : 0)
                   : videoTimestamp(cursor->input->streams[video], target, 100);
        if (waiting() || av_seek_frame(cursor->input, video, ts, AVSEEK_FLAG_BACKWARD) < 0) return;
        avcodec_flush_buffers(d);
        cursor->sought = cursor->used = true;
    }
    AVPacket *p = av_packet_alloc();
    if (!p) return;
    if (!decoded) decoded = av_frame_alloc();
    for (int n = 0; decoded && n < 4096; n++) {
        if (waiting() || clock_gettime_nsec_np(CLOCK_UPTIME_RAW) >= deadline) break;
        int r = avcodec_receive_frame(d, decoded);
        if (r == 0) {
            if (decoded->flags & AV_FRAME_FLAG_CORRUPT || decoded->decode_error_flags ||
                decoded->width != width || decoded->height != height) break;
            int64_t stamp = decoded->best_effort_timestamp, index;
            if (container == AVI) {
                if (stamp < 0 || stamp > total + 8) break;
                index = stamp - (d->has_b_frames != 0) - aviEmptyTicks;
            } else {
                index = timedVideoFrame(cursor->input->streams[video], stamp);
                if (index < 0) break;
            }
            if (index < target - 1) continue;
            if (index == target - 1) {
                cursor->aviNext = cursor->lastStop = target;
                cursor->lastTracks = VIDEO;
                cursor->contiguous = true;
            }
            break;
        }
        if (r != AVERROR(EAGAIN) || av_read_frame(cursor->input, p) < 0 ||
            p->flags & AV_PKT_FLAG_CORRUPT) break;
        if (p->stream_index == video) {
            if (container == AVI) preroll(p, target);
            if (submitPacket(d, p) < 0) break;
        }
        av_packet_unref(p);
    }
    av_packet_free(&p);
}

static void block(const char *at, const char *length) {
    int64_t start = frameNumber(at);
    valid(tracks != AUDIO || audio >= 0);
    if (tracks == BOTH) foreground = &movie;
    int64_t key = tracks == VIDEO ? previousKey(start) : -1;
    if (tracks == VIDEO) {
        struct Cursor *other = otherVideo();
        if (canAdvance(other, start, key) &&
            (!canAdvance(foreground, start, key) || other->lastStop > foreground->lastStop)) {
            if (foreground->lastTracks == BOTH) {
                foreground->contiguous = false;
                discardPackets();
            }
            foreground = other;
        }
    }
    cursor = tracks == AUDIO ? &soundtrack : foreground;
    bool resume = tracks == VIDEO ? canAdvance(cursor, start, key)
                                  : cursor->contiguous && start == cursor->lastStop && tracks == cursor->lastTracks;
    if (start == total - 1 && tracks != AUDIO) resume = false;
    nextFrame = start;
    int64_t count = frameNumber(length);
    stopFrame = nextFrame + count;
    valid(count > 0 && stopFrame <= total);
    firstSample = sampleAt(nextFrame);
    stopSample = sampleAt(stopFrame);
    int64_t audioBytes = tracks == VIDEO ? 0 : (stopSample - firstSample) * 2 * channels;
    int frameBytes = tracks == AUDIO ? 0 : 2 * width * height;
    remaining = count * frameBytes + audioBytes;
    if (remaining > (INT64_C(128) << 20) || count * fps.den > 10LL * fps.num) stop(LIMIT);
    if (!cursor->input) openInput();
    if (frameBytes && !picture && !(picture = av_malloc(frameBytes))) stop(LIMIT);
    if (audioBytes && !(sound = av_mallocz(audioBytes))) stop(LIMIT);
    packetCount = 0;
    draining = haveTail = cancelled = false;
    cursor->lastStop = stopFrame;
    cursor->lastTracks = tracks;
    cursor->contiguous = serving && (container != AVI || !audioBytes || !isWMA(cursor->decoder[audio]->codec_id));
    if (resume) {
        if (audioBytes && cursor->audioEnd > firstSample) copyAudio();
        for (unsigned i = 0; i < cursor->input->nb_streams; i++) receiveFrames(i);
    } else {
        resetPosition();
    }
    AVPacket *packet = av_packet_alloc();
    if (!packet) stop(LIMIT);
    while (needed(video) || (audio >= 0 && needed(audio))) {
        if (interrupted()) break;
        if (tracks == BOTH && pendingCount && needed(pending[pendingHead]->stream_index)) {
            AVPacket *p = takePacket();
            decode(p->stream_index, p);
            av_packet_free(&p);
            continue;
        }
        int result = av_read_frame(cursor->input, packet);
        if (result == AVERROR_EOF) {
            draining = true;
            for (unsigned i = 0; i < cursor->input->nb_streams; i++)
                if (needed(i) && !cancelled) decode(i, NULL);
            break;
        }
        check(result);
        valid(++packetCount <= 100000 && (unsigned)packet->stream_index < cursor->input->nb_streams &&
              !(packet->flags & AV_PKT_FLAG_CORRUPT));
        valid(packet->stream_index == video || packet->stream_index == audio);
        if (needed(packet->stream_index)) decode(packet->stream_index, packet);
        else holdPacket(packet);
        av_packet_unref(packet);
    }
    av_packet_free(&packet);
    if (!cancelled && draining && haveTail && nextFrame + 1 == total) {
        writeOutput(picture, frameBytes);
        nextFrame++;
    }
    int tolerance = draining && cursor->audioSamples ? sampleRate : sampleRate / 4;
    if (!cancelled) {
        valid((!frameBytes || nextFrame == stopFrame) && (!audioBytes || cursor->audioEnd >= stopSample - tolerance));
        if (audioBytes) writeOutput((uint8_t *)sound, (int)audioBytes);
    }
    av_freep(&sound);
    if (cancelled || draining || stopFrame == total) cursor->contiguous = false;
    if (cancelled) writeAll((const uint8_t *)&(uint32_t){0}, sizeof(uint32_t));
    else valid(remaining == 0);
}

// Hint the file cache without moving the demuxer's file offset or mutating
// its index. Sparse or absent indexes are normal. A hint is never required.
static void warm(int64_t frame) {
    AVStream *v = movie.input->streams[video];
    int entries = avformat_index_get_entries_count(v);
    if (!entries || frame >= total) return;
    int64_t ts = videoTimestamp(v, frame, 0);
    int64_t lead = av_rescale_q(audio < 0 ? 100 : 250, millis, v->time_base);
    int first = av_index_search_timestamp(v, FFMAX(0, ts - lead), AVSEEK_FLAG_BACKWARD);
    int last = av_index_search_timestamp(v, ts + av_rescale_q(500, millis, v->time_base), AVSEEK_FLAG_ANY);
    if (first < 0 || first >= entries) return;
    const AVIndexEntry *a = avformat_index_get_entry(v, first);
    const AVIndexEntry *b = avformat_index_get_entry(v, last < 0 ? entries - 1 : last);
    struct stat st;
    if (!a || !b || a->pos < 0 || b->pos < a->pos || fstat(inputFD, &st) ||
        b->pos >= st.st_size || b->size < 0 || b->size > st.st_size - b->pos) return;
    int64_t bytes = FFMIN(st.st_size - a->pos, b->pos - a->pos + b->size + 8);
    struct radvisory hint = { .ra_offset = a->pos, .ra_count = (int)FFMIN(bytes, 2 << 20) };
    (void)fcntl(inputFD, F_RDADVISE, &hint);
}

// The one-shot CPU limit must not accumulate across live requests.
static void armDeadline(bool active) {
    struct itimerval timer = { .it_value.tv_sec = active ? 10 : 0 };
    if (setitimer(ITIMER_PROF, &timer, NULL)) stop(LIMIT);
    alarm(active ? 20 : 0);
}

static void session(void) {
    if (fflush(stdout)) stop(IO);
    for (;;) {
        armDeadline(false);
        char line[32];
        size_t usedBytes = 0;
        for (;;) {
            char c;
            ssize_t n = read(commands, &c, 1);
            if (n < 0 && errno == EINTR) continue;
            if (!n && !usedBytes) return;
            if (n != 1) stop(IO);
            if (!usedBytes) armDeadline(true);
            if (c == '\n') break;
            valid(c && usedBytes < sizeof(line) - 1);
            line[usedBytes++] = c;
        }
        line[usedBytes] = 0;
        if (!strcmp(line, "X")) continue;
        if (!strncmp(line, "P ", 2)) {
            predict(line + 2);
            continue;
        }
        if (!strncmp(line, "W ", 2)) {
            warm(frameNumber(line + 2));
            continue;
        }
        tracks = !strncmp(line, "A ", 2) ? AUDIO : !strncmp(line, "V ", 2) ? VIDEO : BOTH;
        framed = tracks != BOTH || !strncmp(line, "S ", 2);
        char *start = line + (framed ? 2 : 0);
        char *count = strchr(start, ' ');
        valid(count != NULL);
        *count++ = 0;
        block(start, count);
    }
}

static int inventory(void) {
    void *state = NULL;
    const AVCodec *codec;
    printf("%s\n%s\n", av_version_info(), avcodec_license());
    while ((codec = av_codec_iterate(&state))) {
        if (!av_codec_is_decoder(codec)) return 1;
        printf("decoder %s\n", codec->name);
    }
    const AVInputFormat *in;
    state = NULL;
    while ((in = av_demuxer_iterate(&state))) printf("demuxer %s\n", in->name);
    state = NULL;
    if (av_muxer_iterate(&state)) return 1;
    state = NULL;
    if (avio_enum_protocols(&state, 0) != NULL) return 1;
    state = NULL;
    if (avio_enum_protocols(&state, 1) != NULL) return 1;
    puts("protocols none");
    return 0;
}

int main(int argc, char **argv) {
    if (argc == 2 && !strcmp(argv[1], "--inventory")) return inventory();
    bool probe = (argc == 2 || argc == 3) && !strcmp(argv[1], "--probe");
    bool streaming = (argc == 4 || argc == 5) && !strcmp(argv[1], "--block");
    serving = argc == 3 && !strcmp(argv[1], "--serve");
    if (!probe && !streaming && !serving) return UNSUPPORTED;
    const char *name = (argc == 3 || argc == 5) ? argv[argc - 1] : "avi";
    if (!strcmp(name, "avi")) container = AVI;
    else if (!strcmp(name, "asf")) container = ASF;
    else if (!strcmp(name, "matroska")) container = MATROSKA;
    else return UNSUPPORTED;
    av_log_set_level(AV_LOG_QUIET);
    av_max_alloc(64 << 20);
    // Bound a bad seek or a stalled read. The parent can also cancel immediately.
    if (serving) {
        struct stat st;
        valid(!fstat(commands, &st) && S_ISFIFO(st.st_mode) && (fcntl(commands, F_GETFL) & O_ACCMODE) == O_RDONLY);
        armDeadline(true);
    } else {
        struct rlimit cpu = {10, 10};
        if (setrlimit(RLIMIT_CPU, &cpu) != 0) stop(LIMIT);
        alarm(20);
    }
    openInput();
    describe(probe || serving);
    if (serving) session();
    if (streaming) block(argv[2], argv[3]);
    return fflush(stdout) == 0 ? 0 : IO;
}
