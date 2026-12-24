#import "Finger.h"
#import <UIKit/UIKit.h>
#import <XCTest/XCTest.h>

// Part of XCTest, but not in its headers. Only used to record videos, never in the app.
@interface NSObject (StoreVideoXCTest)
- (id)initForTouchAtPoint:(CGPoint)point offset:(double)offset;
- (void)moveToPoint:(CGPoint)point atOffset:(double)offset;
- (void)liftUpAtOffset:(double)offset;
- (id)initWithName:(NSString *)name interfaceOrientation:(UIInterfaceOrientation)orientation;
- (void)addPointerEventPath:(id)path;
- (BOOL)synthesizeWithError:(NSError **)error;
@end

@implementation Finger
+ (NSString *)follow:(NSArray<NSValue *> *)points times:(NSArray<NSNumber *> *)times lift:(double)lift orientation:(NSInteger)orientation {
    return [self follow:points and:nil times:times lift:lift orientation:orientation];
}

+ (NSString *)follow:(NSArray<NSValue *> *)points and:(NSArray<NSValue *> *)others times:(NSArray<NSNumber *> *)times lift:(double)lift orientation:(NSInteger)orientation {
    Class pathClass = NSClassFromString(@"XCPointerEventPath"), recordClass = NSClassFromString(@"XCSynthesizedEventRecord");
    if (!pathClass || !recordClass) return @"this Xcode has no pointer paths";
    @try {
        id path = [[pathClass alloc] initForTouchAtPoint:points[0].CGPointValue offset:0];
        for (NSUInteger i = 1; i < points.count; i++) [path moveToPoint:points[i].CGPointValue atOffset:times[i].doubleValue];
        [path liftUpAtOffset:lift];
        id record = [[recordClass alloc] initWithName:@"finger" interfaceOrientation:(UIInterfaceOrientation)orientation];
        [record addPointerEventPath:path];
        if (others) {
            id second = [[pathClass alloc] initForTouchAtPoint:others[0].CGPointValue offset:0];
            for (NSUInteger i = 1; i < others.count; i++) [second moveToPoint:others[i].CGPointValue atOffset:times[i].doubleValue];
            [second liftUpAtOffset:lift];
            [record addPointerEventPath:second];
        }
        NSError *error = nil;
        return [record synthesizeWithError:&error] ? nil : (error.localizedDescription ?: @"the finger did not move");
    } @catch (NSException *e) { return e.reason ?: e.name; }
}
@end
