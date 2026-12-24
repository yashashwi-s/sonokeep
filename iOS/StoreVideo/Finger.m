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

static double width = 0;

@implementation Finger
+ (double)width { return width; }
+ (void)setWidth:(double)value { width = value; }
+ (NSString *)follow:(NSArray<NSValue *> *)points times:(NSArray<NSNumber *> *)times lift:(double)lift orientation:(NSInteger)orientation {
    Class pathClass = NSClassFromString(@"XCPointerEventPath"), recordClass = NSClassFromString(@"XCSynthesizedEventRecord");
    if (!pathClass || !recordClass) return @"this Xcode has no pointer paths";
    // The simulator takes points as if the iPad stood upright, also when it is turned. So they are turned here.
    if (orientation == 3) {
        NSMutableArray *turned = [NSMutableArray array];
        for (NSValue *v in points) [turned addObject:[NSValue valueWithCGPoint:CGPointMake(width - v.CGPointValue.y, v.CGPointValue.x)]];
        points = turned;
        orientation = 1;
    }
    @try {
        id path = [[pathClass alloc] initForTouchAtPoint:points[0].CGPointValue offset:0];
        for (NSUInteger i = 1; i < points.count; i++) [path moveToPoint:points[i].CGPointValue atOffset:times[i].doubleValue];
        [path liftUpAtOffset:lift];
        id record = [[recordClass alloc] initWithName:@"finger" interfaceOrientation:(UIInterfaceOrientation)orientation];
        [record addPointerEventPath:path];
        NSError *error = nil;
        return [record synthesizeWithError:&error] ? nil : (error.localizedDescription ?: @"the finger did not move");
    } @catch (NSException *e) { return e.reason ?: e.name; }
}
@end
