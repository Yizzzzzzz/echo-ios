#import <AVFoundation/AVFoundation.h>
#import <stdint.h>

NS_ASSUME_NONNULL_BEGIN
/// Main-thread handle. The tap retains only its meter, never the player or this handle.
@interface EchoAudioTap : NSObject
- (nullable instancetype)initWithItem:(AVPlayerItem *)item;
- (instancetype)init NS_UNAVAILABLE;
- (BOOL)isAttachedToItem:(AVPlayerItem *)item NS_SWIFT_NAME(isAttached(to:));
- (void)detach;
/// 采样门控布尔：关闭时音频完全透传、零 RMS 计算、不触碰 audioMix，消除页面开关卡顿。
@property (nonatomic) BOOL samplingEnabled;
@property (nonatomic, readonly) BOOL failed;
@property (nonatomic, readonly) uint64_t sampleCount;
@property (nonatomic, readonly) float level;
@property (nonatomic, readonly) float beat;
@end
NS_ASSUME_NONNULL_END
