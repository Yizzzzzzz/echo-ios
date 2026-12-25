#import <XCTest/XCTest.h>
#import "../Echo/Player/EchoAudioMeter.h"

@interface AudioMeterTests : XCTestCase
@end

@implementation AudioMeterTests
- (void)testRMSAcrossPlanesAndNonFiniteInput {
    EchoRMS rms = {0};
    XCTAssertEqual(EchoRootMeanSquare(rms), 0);
    EchoAccumulateFloat(&rms, (float[]){2, -1}, 2);
    EchoAccumulateFloat(&rms, (float[]){NAN, INFINITY}, 2);
    XCTAssertEqualWithAccuracy(EchoRootMeanSquare(rms), sqrt(0.5), 1e-6);
    EchoRMS integer = {0};
    EchoAccumulateInt16(&integer, (int16_t[]){-16384, 16384}, 2);
    XCTAssertEqualWithAccuracy(EchoRootMeanSquare(integer), 0.5, 1e-6);
}

- (void)testImpulseGapAndElapsedTimeDecay {
    EchoEnvelope e = {0};
    EchoUpdateEnvelope(&e, 0, 1);
    XCTAssertEqual(e.beat, 0);
    EchoUpdateEnvelope(&e, 0.25, 2);
    XCTAssertEqual(e.beat, 1);
    XCTAssertEqualWithAccuracy(e.level, 0.58, 1e-6);
    EchoUpdateEnvelope(&e, 1, 2.1);
    XCTAssertEqualWithAccuracy(e.beat, pow(0.9, 6), 1e-6);
    EchoUpdateEnvelope(&e, 1, 2.13);
    XCTAssertEqual(e.beat, 1);
    XCTAssertEqual(e.level, 1);
    for (int i = 1; i <= 180; ++i) EchoUpdateEnvelope(&e, 1, 2.13 + i / 60.0);
    XCTAssertLessThan(e.beat, 0.001);
    EchoUpdateEnvelope(&e, 0, 6);
    XCTAssertEqual(e.level, 0);
}
@end
