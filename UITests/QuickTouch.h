#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Fingers with an exact timetable. `XCUICoordinate.tap()` waits for the app to come to rest before and after every tap, so
/// it cannot press «+» while a sheet is still closing. This plays the touch at once. One `play` is one touch: idle time inside
/// an event is squeezed out by the simulator, so a pause goes between two plays; a play itself takes about 0.26 s. XCTest's private classes, as WebDriverAgent uses them: for the test bundle only, never for the app.
@interface QuickTouch : NSObject
/// A touch at `point` (screen points), `at` seconds from the start, lifted after 40 ms.
- (void)tap:(CGPoint)point at:(NSTimeInterval)at;
/// A touch held for `duration`.
- (void)hold:(CGPoint)point at:(NSTimeInterval)at duration:(NSTimeInterval)duration;
/// A straight drag that lets go while still moving.
- (void)dragFrom:(CGPoint)from to:(CGPoint)to at:(NSTimeInterval)at duration:(NSTimeInterval)duration;
/// Plays everything added and returns when the last finger is up. NO when this Xcode has no such event.
- (BOOL)play;
@end

NS_ASSUME_NONNULL_END
