#import "QuickTouch.h"
#import <UIKit/UIKit.h>

@interface NSObject (QuickTouchPrivate)
- (instancetype)initForTouchAtPoint:(CGPoint)point offset:(NSTimeInterval)offset;
- (void)moveToPoint:(CGPoint)point atOffset:(NSTimeInterval)offset;
- (void)liftUpAtOffset:(NSTimeInterval)offset;
- (instancetype)initWithName:(NSString *)name interfaceOrientation:(NSInteger)orientation;
- (void)addPointerEventPath:(id)path;
- (BOOL)synthesizeWithError:(NSError **)error;
@end

@implementation QuickTouch {
    NSMutableArray *_paths;
}

- (instancetype)init {
    if ((self = [super init])) _paths = [NSMutableArray array];
    return self;
}

- (id)pathAt:(CGPoint)point offset:(NSTimeInterval)offset {
    Class path = NSClassFromString(@"XCPointerEventPath");
    if (![path instancesRespondToSelector:@selector(initForTouchAtPoint:offset:)]) return nil;
    return [[path alloc] initForTouchAtPoint:point offset:offset];
}

- (void)tap:(CGPoint)point at:(NSTimeInterval)at { [self hold:point at:at duration:0.04]; }

- (void)hold:(CGPoint)point at:(NSTimeInterval)at duration:(NSTimeInterval)duration {
    id path = [self pathAt:point offset:at];
    if (!path) return;
    [path liftUpAtOffset:at + duration];
    [_paths addObject:path];
}

- (void)dragFrom:(CGPoint)from to:(CGPoint)to at:(NSTimeInterval)at duration:(NSTimeInterval)duration {
    id path = [self pathAt:from offset:at];
    if (!path) return;
    NSInteger steps = MAX(2, (NSInteger)(duration * 60));
    for (NSInteger step = 1; step <= steps; step++) {
        CGFloat part = (CGFloat)step / steps;
        [path moveToPoint:CGPointMake(from.x + (to.x - from.x) * part, from.y + (to.y - from.y) * part) atOffset:at + duration * part];
    }
    [path liftUpAtOffset:at + duration + 0.005];
    [_paths addObject:path];
}

- (BOOL)play {
    Class record = NSClassFromString(@"XCSynthesizedEventRecord");
    if (!_paths.count || ![record instancesRespondToSelector:@selector(synthesizeWithError:)]) return NO;
    id event = [[record alloc] initWithName:@"Quick taps" interfaceOrientation:UIInterfaceOrientationPortrait];
    for (id path in _paths) [event addPointerEventPath:path];
    [_paths removeAllObjects];
    NSError *error = nil;
    BOOL played = [event synthesizeWithError:&error];
    if (!played) NSLog(@"QuickTouch: %@", error);
    return played;
}

@end
