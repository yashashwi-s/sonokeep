#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

/// One finger that follows a path at an exact speed. XCTest's own drag only knows straight lines at one speed,
/// and that is what makes a robot look like a robot.
@interface Finger : NSObject
/// points: CGPoint values, times: seconds from the start, one for each point. Returns what went wrong, or nil.
+ (nullable NSString *)follow:(nonnull NSArray<NSValue *> *)points times:(nonnull NSArray<NSNumber *> *)times lift:(double)lift orientation:(NSInteger)orientation;
/// Two fingers at the same time.
+ (nullable NSString *)follow:(nonnull NSArray<NSValue *> *)points and:(nullable NSArray<NSValue *> *)others times:(nonnull NSArray<NSNumber *> *)times lift:(double)lift orientation:(NSInteger)orientation;
@end
