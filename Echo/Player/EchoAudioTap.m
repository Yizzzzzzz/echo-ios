#import "EchoAudioTap.h"
#import "EchoAudioMeter.h"
#import <AVFoundation/AVFoundation.h>
#import <MediaToolbox/MediaToolbox.h>
#import <dispatch/dispatch.h>
#import <stdatomic.h>
#import <stdbool.h>
#import <time.h>

// AVFoundation can finish rendering after the item has been detached. The tap
// owns this state until finalize. Only atomic scalar snapshots cross threads.
@interface EchoMeterState : NSObject {
@public
    EchoEnvelope envelope;
    BOOL floatPCM;
    _Atomic(bool) samplingEnabled;
    _Atomic(bool) failed;
    _Atomic(uint64_t) sampleCount;
    _Atomic(float) level, beat;
}
@end
@implementation EchoMeterState
@end

static void meterInit(MTAudioProcessingTapRef tap, void *info, void **storage) {
    (void)tap;
    *storage = info ? (void *)CFRetain(info) : NULL;
}

static void meterFinalize(MTAudioProcessingTapRef tap) {
    void *storage = MTAudioProcessingTapGetStorage(tap);
    if (storage) CFRelease(storage);
}

static void meterPrepare(MTAudioProcessingTapRef tap, CMItemCount maxFrames,
                         const AudioStreamBasicDescription *format) {
    (void)maxFrames;
    EchoMeterState * __unsafe_unretained state = (__bridge EchoMeterState *)MTAudioProcessingTapGetStorage(tap);
    if (!state) return;
    state->envelope = (EchoEnvelope){0};
    atomic_store(&state->level, 0.0f);
    atomic_store(&state->beat, 0.0f);
    if (!format) {
        atomic_store(&state->failed, true);
        return;
    }
    AudioFormatFlags flags = format->mFormatFlags;
    state->floatPCM = (flags & kAudioFormatFlagIsFloat) && format->mBitsPerChannel == 32;
    BOOL intPCM = (flags & kAudioFormatFlagIsSignedInteger) && format->mBitsPerChannel == 16;
    UInt32 channelsPerBuffer = (flags & kAudioFormatFlagIsNonInterleaved) ? 1 : format->mChannelsPerFrame;
    BOOL packed = (flags & kAudioFormatFlagIsPacked)
        || (channelsPerBuffer > 0 && format->mBytesPerFrame == (format->mBitsPerChannel / 8) * channelsPerBuffer);
    if (format->mFormatID != kAudioFormatLinearPCM || (flags & kAudioFormatFlagIsBigEndian)
        || !packed || !(state->floatPCM || intPCM)) {
        atomic_store(&state->failed, true);
    }
}

static void meterUnprepare(MTAudioProcessingTapRef tap) {
    EchoMeterState * __unsafe_unretained state = (__bridge EchoMeterState *)MTAudioProcessingTapGetStorage(tap);
    if (!state) return;
    state->envelope = (EchoEnvelope){0};
    atomic_store(&state->level, 0.0f);
    atomic_store(&state->beat, 0.0f);
}

static void meterProcess(MTAudioProcessingTapRef tap, CMItemCount frames, MTAudioProcessingTapFlags flags,
                         AudioBufferList *buffers, CMItemCount *produced, MTAudioProcessingTapFlags *outFlags) {
    (void)flags;
    // Always pass through the source's buffers, frame count and flags untouched.
    // No locks, heap allocation, UI dispatch or changes to gain/time pitch.
    OSStatus result = MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, outFlags, NULL, produced);
    EchoMeterState * __unsafe_unretained state = (__bridge EchoMeterState *)MTAudioProcessingTapGetStorage(tap);
    if (result != noErr) {
        if (produced) *produced = 0;
        if (outFlags) *outFlags = 0;
        if (state) atomic_store(&state->failed, true);
        return;
    }
    if (!state || !produced || *produced <= 0 || !buffers || atomic_load(&state->failed)) return;
    // 门控静默态：只透传源音频缓冲，跳过包络采样计算，避免页面切换重建 audioMix。
    if (!atomic_load_explicit(&state->samplingEnabled, memory_order_relaxed)) {
        return;
    }
    EchoRMS rms = {0};
    size_t sampleBytes = state->floatPCM ? sizeof(float) : sizeof(int16_t);
    for (UInt32 i = 0; i < buffers->mNumberBuffers; ++i) {
        AudioBuffer buffer = buffers->mBuffers[i];
        if (!buffer.mData || buffer.mDataByteSize == 0 || buffer.mNumberChannels == 0) continue;
        size_t count = (size_t)*produced * buffer.mNumberChannels;
        if (count > buffer.mDataByteSize / sampleBytes) {
            atomic_store(&state->failed, true);
            return;
        }
        if (state->floatPCM) {
            EchoAccumulateFloat(&rms, buffer.mData, count);
        } else {
            EchoAccumulateInt16(&rms, buffer.mData, count);
        }
    }
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    atomic_fetch_add(&state->sampleCount, (uint64_t)1);
    EchoUpdateEnvelope(&state->envelope, EchoRootMeanSquare(rms), now * 1e-9);
    atomic_store(&state->level, state->envelope.level);
    atomic_store(&state->beat, state->envelope.beat);
}

@implementation EchoAudioTap {
    __weak AVPlayerItem *_item;
    EchoMeterState *_state;
    MTAudioProcessingTapRef _tap;
}

- (instancetype)initWithItem:(AVPlayerItem *)item {
    self = [super init];
    if (!self) return nil;
    @try {
        if (item.audioMix || item.status != AVPlayerItemStatusReadyToPlay) return nil;
        // Use the already selected track, including for the custom resource loader.
        AVAssetTrack *track = nil;
        for (AVPlayerItemTrack *candidate in item.tracks) {
            if (candidate.enabled && [candidate.assetTrack.mediaType isEqualToString:AVMediaTypeAudio]) {
                track = candidate.assetTrack;
                break;
            }
        }
        if (!track) return nil;
        _state = [EchoMeterState new];
        atomic_init(&_state->samplingEnabled, false);
        atomic_init(&_state->failed, false);
        atomic_init(&_state->sampleCount, 0);
        atomic_init(&_state->level, 0.0f);
        atomic_init(&_state->beat, 0.0f);
        MTAudioProcessingTapCallbacks callbacks = {
            .version = kMTAudioProcessingTapCallbacksVersion_0,
            .clientInfo = (__bridge void *)_state,
            .init = meterInit,
            .finalize = meterFinalize,
            .prepare = meterPrepare,
            .unprepare = meterUnprepare,
            .process = meterProcess
        };
        if (MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects, &_tap) != noErr || !_tap) {
            if (_tap) {
                CFRelease(_tap);
                _tap = NULL;
            }
            return nil;
        }
        AVMutableAudioMixInputParameters *input = [AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:track];
        input.audioTimePitchAlgorithm = item.audioTimePitchAlgorithm;
        input.audioTapProcessor = _tap;
        AVMutableAudioMix *mix = [AVMutableAudioMix audioMix];
        mix.inputParameters = @[input];
        _item = item;
        item.audioMix = mix;
    } @catch (NSException *exception) {
        [self detach];
        return nil;
    }
    return self;
}

- (BOOL)isAttachedToItem:(AVPlayerItem *)item {
    return _tap != NULL && _item == item;
}

- (BOOL)samplingEnabled {
    return _state ? atomic_load_explicit(&_state->samplingEnabled, memory_order_relaxed) : NO;
}

- (void)setSamplingEnabled:(BOOL)enabled {
    if (!_state) return;
    atomic_store_explicit(&_state->samplingEnabled, (bool)enabled, memory_order_relaxed);
    if (!enabled) {
        atomic_store_explicit(&_state->level, 0.0f, memory_order_relaxed);
        atomic_store_explicit(&_state->beat, 0.0f, memory_order_relaxed);
    }
}

- (BOOL)failed { return atomic_load(&_state->failed); }
- (uint64_t)sampleCount { return atomic_load(&_state->sampleCount); }
- (float)level { return atomic_load(&_state->level); }
- (float)beat { return atomic_load(&_state->beat); }

- (void)detach {
    MTAudioProcessingTapRef tap = _tap;
    if (!tap) return;
    _tap = NULL;
    AVPlayerItem *item = _item;
    _item = nil;
    EchoMeterState *state = _state;
    if (item) {
        void (^clearMix)(void) = ^{
            @try {
                if (item.audioMix.inputParameters.firstObject.audioTapProcessor == tap) {
                    item.audioMix = nil;
                }
            } @catch (NSException *exception) {
                if (state) atomic_store(&state->failed, true);
            }
            CFRelease(tap);
        };
        if ([NSThread isMainThread]) {
            clearMix();
        } else {
            dispatch_async(dispatch_get_main_queue(), clearMix);
        }
    } else {
        CFRelease(tap);
    }
}

- (void)dealloc { [self detach]; }
@end
